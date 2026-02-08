defmodule Orchestrator.PipelineExecutor do
  @moduledoc """
  Executes pipelines using a work-tree execution model.

  ## Architecture

  The executor uses a flat map of `WorkUnit` structs to track pipeline state.
  Each DAG node becomes one work unit, with `blocked_by` edges encoding ordering.
  `WorkTree` queries (ready_units, root_complete?, completed_parents) drive scheduling.

  ## Execution Flow

  1. On init, loads the DAG template and converts nodes into WorkUnit structs
  2. Finds ready units via `WorkTree.ready_units/1`
  3. Spawns agents for ready units up to `max_agents`, tracking them in `active`
  4. On agent completion, marks units complete and sends `:schedule_ready`
  5. Detects completed parent groupings and root completion

  ## Recovery

  When an agent fails due to a missing tool:
  1. The failed unit is marked failed
  2. An image-builder unit and retry unit are added to the tree
  3. After image rebuild, the retry unit re-executes the failed step
  """

  use GenServer
  require Logger

  @doc false
  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary,
      shutdown: 5_000
    }
  end

  alias Orchestrator.{ChainRestart, Events, WorkUnit, WorkTree, WorkOutput, SandboxSupervisor}
  alias Orchestrator.WorkTree.Persistence, as: TreePersistence
  alias Orchestrator.Sandbox.ImageManager
  alias Orchestrator.ProjectImageBuilder

  defstruct [
    :project_path,
    :design_doc,
    :run_id,
    :supervisor,
    :pubsub,
    :max_agents,
    :dag,
    status: :running,
    units: %{},           # %{id => WorkUnit}
    active: %{},          # %{container_id => unit_id}
    outputs: %{},          # %{unit_id => WorkOutput}
    total_cost: 0.0
  ]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  def get_state(pid) do
    GenServer.call(pid, :get_state)
  end

  def approve_checkpoint(pid) do
    GenServer.cast(pid, :approve_checkpoint)
  end

  def abort(pid) do
    GenServer.cast(pid, :abort)
  end

  @doc """
  Checks node output for a missing_tool error report.

  Returns:
  - {:missing_tool, tool_name, context} if a missing tool was reported
  - nil otherwise
  """
  @spec detect_missing_tool(map()) :: {:missing_tool, String.t(), String.t()} | nil
  def detect_missing_tool(%{"error" => "missing_tool", "tool" => tool, "context" => context}) do
    {:missing_tool, tool, context}
  end

  def detect_missing_tool(%{"error" => "missing_tool", "tool" => tool}) do
    {:missing_tool, tool, ""}
  end

  def detect_missing_tool(_output), do: nil

  @doc """
  Checks the node output file for missing_tool error after agent failure.

  This is called when an agent exits with an error to determine if the failure
  was due to a missing tool that could be resolved by rebuilding the image.

  Returns:
  - {:missing_tool, tool_name, context} if a missing tool was reported
  - nil otherwise
  """
  @spec check_for_missing_tool_on_failure(String.t(), String.t(), String.t()) :: {:missing_tool, String.t(), String.t()} | nil
  def check_for_missing_tool_on_failure(project_path, run_id, node_type) do
    case read_node_output(project_path, run_id, node_type) do
      {:ok, output} -> detect_missing_tool(output)
      {:error, _} -> nil
    end
  end

  @doc """
  Handles a missing tool report by updating requirements.txt and triggering rebuild.

  This function:
  1. Appends the missing tool to requirements.txt with context
  2. Returns :rebuild_required to signal the caller to trigger image rebuild
  """
  @spec handle_missing_tool(map(), {:missing_tool, String.t(), String.t()}) :: :rebuild_required
  def handle_missing_tool(%{project_path: project_path}, {:missing_tool, tool, context}) do
    req_path = Path.join([project_path, ".ilyk3k", "requirements.txt"])

    # Read existing content
    existing =
      case File.read(req_path) do
        {:ok, content} -> content
        {:error, _} -> "# Requirements\n"
      end

    # Append the missing tool with context
    comment = if context != "", do: " (#{context})", else: ""
    new_line = "\n# Auto-discovered (missing at runtime)\n#{tool}#{comment}\n"

    # Write back
    File.write!(req_path, existing <> new_line)

    :rebuild_required
  end

  @doc """
  Builds the context prompt for a specific unit, dispatching by role.

  - Fan-out children: get bead-specific data + chain predecessor output + pre-fan-out outputs
  - Fan-in nodes: get collected outputs from all children of parent deps + pre-fan-out outputs
  - Sequential nodes: get all prior outputs
  """
  @spec build_context_prompt(map(), WorkUnit.t()) :: String.t()
  def build_context_prompt(state, unit) do
    outputs_dir = ".ilyk3k/runs/#{state.run_id}/outputs"

    base = """
    [Pipeline context]
    Design document: #{state.design_doc}
    Output directory: #{outputs_dir}
    Write your output to: #{outputs_dir}/#{unit.id}.json
    """

    cond do
      # Fan-out child: gets bead data + chain predecessor output + pre-fan-out outputs
      unit.parent != nil ->
        bead_section = """

        [Bead assignment]
        Bead ID: #{unit.data["bead_id"]}
        Bead title: #{unit.data["bead_title"]}
        Bead description: #{unit.data["bead_description"]}
        """

        # Chain predecessor outputs (from blocked_by)
        chain_outputs =
          format_output_section(
            unit.blocked_by
            |> Enum.map(fn dep_id -> {dep_id, Map.get(state.outputs, dep_id)} end)
            |> Enum.reject(fn {_, o} -> is_nil(o) end),
            "Chain predecessor outputs"
          )

        # Pre-fan-out outputs (outputs from units with no parent)
        pre_outputs =
          format_output_section(
            state.outputs
            |> Enum.filter(fn {uid, _} ->
              u = Map.get(state.units, uid)
              u && u.parent == nil
            end),
            "Pre-fan-out outputs"
          )

        base <> pre_outputs <> bead_section <> chain_outputs

      # Fan-in node: blocked by a parent grouping -> collect child outputs
      has_parent_dependency?(unit, state.units) ->
        parent_dep_ids =
          Enum.filter(unit.blocked_by || [], fn dep_id ->
            dep = Map.get(state.units, dep_id)
            dep != nil and has_children?(dep_id, state.units)
          end)

        # Collect outputs from all children of parent deps
        collected =
          Enum.flat_map(parent_dep_ids, fn parent_id ->
            WorkUnit.children(parent_id, state.units)
            |> Enum.map(fn child -> {child.id, Map.get(state.outputs, child.id)} end)
            |> Enum.reject(fn {_, o} -> is_nil(o) end)
          end)

        # Pre-fan-out outputs (non-parent, non-child outputs)
        pre_outputs =
          format_output_section(
            state.outputs
            |> Enum.filter(fn {uid, _} ->
              u = Map.get(state.units, uid)
              u && u.parent == nil && uid not in parent_dep_ids
            end),
            "Previous step outputs"
          )

        collected_section = format_output_section(collected, "Collected outputs from parallel group")

        base <> pre_outputs <> collected_section

      # Sequential: all prior outputs
      true ->
        all_outputs =
          format_output_section(
            Enum.to_list(state.outputs),
            "Previous step outputs"
          )

        base <> all_outputs
    end
  end

  @doc """
  Builds the context prompt to inject into a unit's agent prompt.

  Legacy 1-arity version for backward compatibility.
  """
  @spec build_context_prompt(map()) :: String.t()
  def build_context_prompt(state) do
    outputs_dir = ".ilyk3k/runs/#{state.run_id}/outputs"

    if map_size(state.outputs) == 0 do
      # First unit - provide design doc
      """
      [Pipeline context]
      Design document: #{state.design_doc}
      Output directory: #{outputs_dir}
      Write your output to: #{outputs_dir}/<your-node-id>.json

      """
    else
      # Subsequent unit - provide previous outputs
      outputs_text =
        state.outputs
        |> Enum.map(fn {unit_id, output} ->
          result = if output.result, do: Jason.encode!(output.result), else: "(no result)"
          "- #{unit_id}: #{result}"
        end)
        |> Enum.join("\n")

      """
      [Pipeline context]
      Design document: #{state.design_doc}
      Output directory: #{outputs_dir}
      Write your output to: #{outputs_dir}/<your-node-id>.json
      Previous step outputs:
      #{outputs_text}

      """
    end
  end

  defp format_output_section([], _heading), do: ""

  defp format_output_section(outputs, heading) do
    text =
      Enum.map(outputs, fn {uid, output} ->
        result = if output && output.result, do: Jason.encode!(output.result), else: "(no result)"
        "- #{uid}: #{result}"
      end)
      |> Enum.join("\n")

    "\n#{heading}:\n#{text}\n"
  end

  defp has_parent_dependency?(unit, units) do
    Enum.any?(unit.blocked_by || [], fn dep_id ->
      dep = Map.get(units, dep_id)
      dep != nil and has_children?(dep_id, units)
    end)
  end

  defp has_children?(parent_id, units) do
    Enum.any?(units, fn {_id, u} -> u.parent == parent_id end)
  end

  defp fan_in_parent_has_failure?(parent_id, units) do
    children = WorkUnit.children(parent_id, units)
    children != [] and
      Enum.all?(children, fn c -> c.status in [:completed, :failed] end) and
      Enum.any?(children, fn c -> c.status == :failed end)
  end

  @doc """
  Reads the output file for a completed node.
  """
  @spec read_node_output(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read_node_output(project_path, run_id, node_id) do
    path = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs", "#{node_id}.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, data}
          {:error, reason} -> {:error, {:invalid_json, reason}}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Reads the output file for a completed worker bead.
  """
  @spec read_worker_output(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read_worker_output(project_path, run_id, bead_id) do
    path = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs", "worker-#{bead_id}.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, data}
          {:error, reason} -> {:error, {:invalid_json, reason}}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_path = Keyword.fetch!(opts, :project_path)
    design_doc = Keyword.fetch!(opts, :design_doc)
    max_agents = Keyword.get(opts, :max_agents, Keyword.get(opts, :max_workers, 3))
    supervisor = Keyword.get(opts, :supervisor, SandboxSupervisor)
    pubsub = Keyword.get(opts, :pubsub)

    # Generate run_id
    run_id = "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"

    # Load DAG template
    dag = Orchestrator.DAG.load(project_path)

    # Build blocked_by from edges
    blocked_by_map = dag.edges
      |> Enum.reject(&is_nil(&1.to))
      |> Enum.group_by(& &1.to, & &1.from)

    # Convert DAG nodes to WorkUnits
    units = dag.nodes
      |> Enum.map(fn dag_node ->
        deps = Map.get(blocked_by_map, dag_node.id, [])
        unit = WorkUnit.new(%{
          id: dag_node.id,
          title: dag_node.name || dag_node.id,
          type: :implement,
          blocked_by: deps,
          data: %{agent_config: dag_node.agent_config}
        })
        {unit.id, unit}
      end)
      |> Map.new()

    # Ensure runs directory exists and persist initial work tree
    runs_dir = Path.join([project_path, ".ilyk3k", "runs"])
    File.mkdir_p!(runs_dir)
    :ok = TreePersistence.save(project_path, run_id, units)

    # Save run metadata
    TreePersistence.save_metadata(project_path, run_id, %{
      "template_source" => design_doc,
      "commit_sha" => get_commit_sha(project_path),
      "started_at" => DateTime.to_iso8601(DateTime.utc_now())
    })

    # Register with PipelineRegistry for lookup by run_id
    Registry.register(Orchestrator.PipelineRegistry, run_id, %{
      project_path: project_path,
      design_doc: design_doc
    })

    # Ensure pipeline outputs directory exists (scoped per run)
    outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    state = %__MODULE__{
      project_path: project_path,
      design_doc: design_doc,
      run_id: run_id,
      supervisor: supervisor,
      pubsub: pubsub,
      max_agents: max_agents,
      units: units,
      dag: dag
    }

    # Subscribe to sandbox events if pubsub configured
    if pubsub do
      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub, "sandbox:#{project_id}")
    end

    # Tell the Blackboard about this run
    project_id = Path.basename(project_path)
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :blackboard}) do
      [{bb_pid, _}] -> Orchestrator.Blackboard.set_run(bb_pid, run_id)
      _ -> :ok
    end

    # Start scheduling ready units (async to not block init)
    send(self(), :schedule_ready)

    {:ok, state}
  end

  @impl true
  def handle_call(:get_state, _from, state) do
    public_state = %{
      run_id: state.run_id,
      design_doc: state.design_doc,
      status: state.status,
      max_agents: state.max_agents,
      units: state.units,
      active: state.active,
      outputs: state.outputs,
      dag: state.dag
    }

    {:reply, public_state, state}
  end

  @impl true
  def handle_call({:retry_work_unit, unit_id}, _from, state) do
    case Map.get(state.units, unit_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      %{status: status} when status not in [:failed] ->
        {:reply, {:error, :not_failed}, state}

      unit ->
        reset_unit = WorkUnit.reset_for_retry(unit)
        units = Map.put(state.units, unit_id, reset_unit)
        outputs = Map.delete(state.outputs, unit_id)
        TreePersistence.save(state.project_path, state.run_id, units)
        send(self(), :schedule_ready)
        {:reply, :ok, %{state | units: units, outputs: outputs}}
    end
  end

  @impl true
  def handle_cast(:approve_checkpoint, %{status: :paused} = state) do
    send(self(), :schedule_ready)
    {:noreply, %{state | status: :running}}
  end

  def handle_cast(:approve_checkpoint, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast(:abort, state) do
    # Stop all agents in active map
    Enum.each(state.active, fn {container_id, _unit_id} ->
      SandboxSupervisor.stop_container(state.supervisor, container_id)
    end)

    # Mark any running units as failed
    new_units = Enum.reduce(state.units, state.units, fn {unit_id, unit}, acc ->
      if unit.status == :running do
        failed_unit = WorkUnit.fail(unit, "aborted")
        Map.put(acc, unit_id, failed_unit)
      else
        acc
      end
    end)

    TreePersistence.save(state.project_path, state.run_id, new_units)
    broadcast_state_change(state, :aborted)

    {:stop, :normal, %{state | status: :failed, units: new_units, active: %{}}}
  end

  # Schedule ready units
  @impl true
  def handle_info(:schedule_ready, state) do
    ready = WorkTree.ready_units(state.units, build_concurrency_limits(state))

    # Check for fan-in with failure: if any ready unit is blocked by a parent
    # whose children are all terminal but some failed, pause the pipeline
    {fan_in_blocked, runnable} = Enum.split_with(ready, fn unit ->
      Enum.any?(unit.blocked_by, fn dep_id ->
        has_children?(dep_id, state.units) and
          fan_in_parent_has_failure?(dep_id, state.units)
      end)
    end)

    state = if fan_in_blocked != [] do
      Logger.info("Fan-in paused: parent grouping has failed children. Requires approval.")
      broadcast_state_change(state, {:requires_approval, state.run_id, "check and address failure"})
      %{state | status: :paused}
    else
      state
    end

    # If paused, don't spawn anything
    if state.status == :paused do
      {:noreply, state}
    else
      active_count = map_size(state.active)
      slots = state.max_agents - active_count
      {to_start, _rest} = Enum.split(runnable, max(slots, 0))

      state = Enum.reduce(to_start, state, fn unit, acc ->
        spawn_unit(acc, unit)
      end)

      # Check if we're done (no active units and no ready units means pipeline finished)
      if map_size(state.active) == 0 and WorkTree.ready_units(state.units, build_concurrency_limits(state)) == [] do
        if WorkTree.root_complete?(state.units) do
          stats = WorkTree.stats(state.units)
          # Determine final status based on whether any units failed
          final_status = if stats.failed > 0, do: :failed, else: :completed

          # Promote run-scoped blackboard entries to project scope
          case blackboard_for_project(state) do
            nil -> :ok
            bb_pid -> Orchestrator.Blackboard.promote_run(bb_pid, state.run_id)
          end

          broadcast_state_change(state, Events.run_complete(state.run_id, stats))
          {:noreply, %{state | status: final_status}}
        else
          # Units exist that aren't terminal and aren't ready - might be blocked by failed deps
          any_failed = state.units |> Map.values() |> Enum.any?(&(&1.status == :failed))
          if any_failed do
            {:noreply, %{state | status: :failed}}
          else
            {:noreply, state}
          end
        end
      else
        {:noreply, state}
      end
    end
  end

  # Handle agent success
  @impl true
  def handle_info(
        {:sandbox_output, container_id, %{"type" => "result", "subtype" => "success"}},
        state
      ) do
    case Map.get(state.active, container_id) do
      nil ->
        {:noreply, state}

      unit_id ->
        safe_handle_unit_completion(state, container_id, unit_id, :success)
    end
  end

  # Handle agent failure
  @impl true
  def handle_info(
        {:sandbox_output, container_id, %{"type" => "result", "subtype" => subtype}},
        state
      )
      when subtype in ["error_max_turns", "error_during_execution"] do
    case Map.get(state.active, container_id) do
      nil ->
        {:noreply, state}

      unit_id ->
        safe_handle_unit_completion(state, container_id, unit_id, {:error, subtype})
    end
  end

  @impl true
  def handle_info({:sandbox_output, _agent_id, _output}, state) do
    # Ignore other sandbox output
    {:noreply, state}
  end

  # Handle agent stopped event - agent exited without sending a result message
  @impl true
  def handle_info({:agent_stopped, container_id}, state) do
    case Map.get(state.active, container_id) do
      nil ->
        {:noreply, state}

      unit_id ->
        Logger.info("Agent stopped for unit #{unit_id}, checking output file")

        # Read output file to check for missing_tool or success
        case read_node_output(state.project_path, state.run_id, unit_id) do
          {:ok, output} ->
            case detect_missing_tool(output) do
              {:missing_tool, _tool, _context} = _missing_info ->
                # Treat as failure - safe_handle_unit_completion will check output
                safe_handle_unit_completion(state, container_id, unit_id, {:error, "missing_tool"})

              nil ->
                if output["status"] == "success" do
                  safe_handle_unit_completion(state, container_id, unit_id, :success)
                else
                  safe_handle_unit_completion(state, container_id, unit_id, {:error, "agent_stopped_unexpectedly"})
                end
            end

          {:error, _} ->
            Logger.warning("Agent stopped with no output file for unit #{unit_id}, marking as failed")
            safe_handle_unit_completion(state, container_id, unit_id, {:error, "no_output"})
        end
    end
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(reason, state) do
    Logger.info("PipelineExecutor #{state.run_id} terminating: #{inspect(reason)}")

    # Mark running units as failed. Leave pending units as-is — they
    # accurately reflect "never started". Use direct struct update, not
    # WorkUnit.fail/2, because that function guards on status: :running
    # and we cannot risk raising in terminate/2.
    updated_units =
      state.units
      |> Enum.map(fn {id, unit} ->
        if unit.status == :running do
          {id, %{unit | status: :failed, error: "executor_terminated: #{inspect(reason)}"}}
        else
          {id, unit}
        end
      end)
      |> Map.new()

    TreePersistence.save(state.project_path, state.run_id, updated_units)
    :ok
  end

  # Private functions

  defp spawn_unit(state, unit) do
    if unit.data["agent_config"] == "image-builder" do
      spawn_image_builder_unit(state, unit)
    else
      spawn_worker_unit(state, unit)
    end
  end

  defp spawn_worker_unit(state, unit) do
    context = build_context_prompt(state, unit)

    case SandboxSupervisor.spawn_worker(
      state.supervisor,
      project_id: Path.basename(state.project_path),
      codebase_path: state.project_path,
      bead_id: unit.id,
      bead_title: unit.title || unit.id,
      agent_config: unit.data[:agent_config] || unit.data["agent_config"],
      context_prompt: context,
      env: []
    ) do
      {:ok, container} ->
        started_unit = WorkUnit.start(unit, container.id)
        units = Map.put(state.units, unit.id, started_unit)
        active = Map.put(state.active, container.id, unit.id)
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.work_unit_started(state.run_id, unit.id, container.id))
        %{state | units: units, active: active}

      {:error, reason} ->
        Logger.error("Failed to spawn unit #{unit.id}: #{inspect(reason)}")
        failed_unit = unit |> WorkUnit.start("spawn-failed") |> WorkUnit.fail(inspect(reason))
        units = Map.put(state.units, unit.id, failed_unit)
        broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit.id, inspect(reason)))
        %{state | units: units}
    end
  end

  defp spawn_image_builder_unit(state, unit) do
    acceptance_criteria = unit.data["context"] || "Rebuild image for missing tool: #{unit.data["tool"]}"

    case SandboxSupervisor.spawn_image_builder(
      state.supervisor,
      project_id: Path.basename(state.project_path),
      codebase_path: state.project_path,
      acceptance_criteria: acceptance_criteria,
      env: []
    ) do
      {:ok, container} ->
        started_unit = WorkUnit.start(unit, container.id)
        units = Map.put(state.units, unit.id, started_unit)
        active = Map.put(state.active, container.id, unit.id)
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.work_unit_started(state.run_id, unit.id, container.id))
        %{state | units: units, active: active}

      {:error, reason} ->
        Logger.error("Failed to spawn image builder #{unit.id}: #{inspect(reason)}")
        failed_unit = unit |> WorkUnit.start("spawn-failed") |> WorkUnit.fail(inspect(reason))
        units = Map.put(state.units, unit.id, failed_unit)
        broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit.id, inspect(reason)))
        %{state | units: units}
    end
  end

  defp handle_unit_completion(state, container_id, unit_id, result) do
    # Clean up blackboard subscriptions for the exiting container
    case blackboard_for_project(state) do
      nil -> :ok
      bb_pid -> Orchestrator.Blackboard.unsubscribe(bb_pid, container_id)
    end

    unit = Map.get(state.units, unit_id)

    # Read output file
    output_data = case read_node_output(state.project_path, state.run_id, unit_id) do
      {:ok, data} -> data
      {:error, _} -> %{}
    end

    # Accumulate cost from output
    cost = output_data["total_cost_usd"] || 0.0
    state = %{state | total_cost: state.total_cost + cost}

    if cost > 0 do
      TreePersistence.update_metadata(state.project_path, state.run_id, %{
        "total_cost_usd" => state.total_cost
      })
    end

    # Check for missing_tool in output (even on "success" - agent may have reported it)
    case detect_missing_tool(output_data) do
      {:missing_tool, tool, context} = missing_info ->
        # Mark unit as failed
        failed_unit = WorkUnit.fail(unit, "missing_tool: #{tool}")
        units = Map.put(state.units, unit_id, failed_unit)
        active = Map.delete(state.active, container_id)

        # Create WorkOutput for the failed unit
        work_output = WorkOutput.new(%{
          work_unit_id: unit_id,
          status: :failure,
          error: "missing_tool: #{tool}",
          container_id: container_id
        })
        outputs = Map.put(state.outputs, unit_id, work_output)

        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit_id, "missing_tool: #{tool}"))

        # Update requirements.txt
        handle_missing_tool(%{project_path: state.project_path}, missing_info)

        # Create image-builder and retry tree units instead of async Task
        # Chain behind any existing pending/running image-builder to serialize
        # Dockerfile edits (only one builder should run at a time).
        builder_id = "image-builder-#{unit_id}"
        builder_blocked_by = last_pending_builder_ids(units)

        builder_unit = WorkUnit.new(%{
          id: builder_id,
          title: "Rebuild image for #{unit_id}",
          type: :implement,
          parent: unit.parent,
          blocked_by: builder_blocked_by,
          data: %{
            "agent_config" => "image-builder",
            "tool" => tool,
            "context" => context,
            "rebuild_for" => unit_id
          }
        })

        retry_id = "retry-#{unit_id}"
        retry_unit = WorkUnit.new(%{
          id: retry_id,
          title: "Retry #{unit.title || unit_id}",
          type: unit.type,
          parent: unit.parent,
          blocked_by: [builder_id],
          data: unit.data
        })

        # Rewire downstream units: anything blocked by the failed unit should
        # now be blocked by the retry unit instead, so the chain continues
        # when the retry completes.
        units =
          Enum.reduce(units, units, fn {id, u}, acc ->
            if unit_id in (u.blocked_by || []) do
              new_blocked = Enum.map(u.blocked_by, fn
                ^unit_id -> retry_id
                other -> other
              end)
              Map.put(acc, id, %{u | blocked_by: new_blocked})
            else
              acc
            end
          end)

        units = Map.merge(units, %{builder_id => builder_unit, retry_id => retry_unit})
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.units_added(state.run_id, [builder_id, retry_id]))

        new_state = %{state | units: units, active: active, outputs: outputs}
        send(self(), :schedule_ready)
        {:noreply, new_state}

      nil ->
        # No missing tool - process normally
        case result do
          :success ->
            completed_unit = WorkUnit.complete(unit, output_data)
            units = Map.put(state.units, unit_id, completed_unit)
            active = Map.delete(state.active, container_id)

            # Create WorkOutput
            work_output = WorkOutput.new(%{
              work_unit_id: unit_id,
              status: :success,
              result: output_data,
              container_id: container_id
            })
            outputs = Map.put(state.outputs, unit_id, work_output)

            TreePersistence.save(state.project_path, state.run_id, units)
            broadcast_state_change(state, Events.work_unit_completed(state.run_id, unit_id))

            new_state = %{state | units: units, active: active, outputs: outputs}

            # Expand fan-out edges if this unit triggers one
            new_state = maybe_expand_fan_out(new_state, unit_id)

            # Assessor: check if completed child needs followup
            new_state = maybe_create_assessor(new_state, unit_id)

            # Assessor: expand approved followup items into new chains
            new_state = maybe_expand_assessor_output(new_state, unit_id)

            # Chain restart: re-run a bead chain when finish-branch signals restart
            new_state = maybe_restart_chain(new_state, unit_id)

            # Build project image after prep-image completes
            {result, new_state} = maybe_build_project_image(new_state, unit_id)

            # If units were added (image-builder + retry), trigger scheduling
            if result == :units_added do
              send(self(), :schedule_ready)
            end

            # Check for completed parent groupings and update their status
            completed_parents = WorkTree.completed_parents(new_state.units)

            new_state = Enum.reduce(completed_parents, new_state, fn parent_id, acc_state ->
              parent = Map.get(acc_state.units, parent_id)
              if parent && parent.status not in [:completed, :failed] do
                children = WorkUnit.children(parent_id, acc_state.units)
                any_failed = Enum.any?(children, & &1.status == :failed)

                updated_parent = if any_failed do
                  %{parent | status: :failed, error: "children failed"}
                else
                  %{parent | status: :completed, completed_at: DateTime.utc_now()}
                end

                updated_units = Map.put(acc_state.units, parent_id, updated_parent)
                TreePersistence.save(acc_state.project_path, acc_state.run_id, updated_units)
                broadcast_state_change(acc_state, Events.grouping_complete(acc_state.run_id, parent_id))
                %{acc_state | units: updated_units}
              else
                broadcast_state_change(acc_state, Events.grouping_complete(acc_state.run_id, parent_id))
                acc_state
              end
            end)

            # Schedule next ready units
            send(self(), :schedule_ready)
            {:noreply, new_state}

          {:error, error_msg} ->
            failed_unit = WorkUnit.fail(unit, error_msg)
            units = Map.put(state.units, unit_id, failed_unit)
            active = Map.delete(state.active, container_id)

            # Create WorkOutput
            work_output = WorkOutput.new(%{
              work_unit_id: unit_id,
              status: :failure,
              error: error_msg,
              container_id: container_id
            })
            outputs = Map.put(state.outputs, unit_id, work_output)

            TreePersistence.save(state.project_path, state.run_id, units)
            broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit_id, error_msg))

            new_state = %{state | units: units, active: active, outputs: outputs}

            # Schedule to check if anything else can run
            send(self(), :schedule_ready)
            {:noreply, new_state}
        end
    end
  end

  defp safe_handle_unit_completion(state, container_id, unit_id, result) do
    try do
      handle_unit_completion(state, container_id, unit_id, result)
    rescue
      e ->
        Logger.error(
          "handle_unit_completion crashed for unit #{unit_id}: " <>
            Exception.format(:error, e, __STACKTRACE__)
        )

        # Ensure blackboard cleanup even if handle_unit_completion crashed
        case blackboard_for_project(state) do
          nil -> :ok
          bb_pid -> Orchestrator.Blackboard.unsubscribe(bb_pid, container_id)
        end

        unit = Map.get(state.units, unit_id)

        updated_units =
          if unit && unit.status == :running do
            Map.put(state.units, unit_id, %{unit | status: :failed, error: "internal_error: #{Exception.message(e)}"})
          else
            state.units
          end

        active = Map.delete(state.active, container_id)
        TreePersistence.save(state.project_path, state.run_id, updated_units)
        broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit_id, "internal_error"))
        send(self(), :schedule_ready)
        {:noreply, %{state | units: updated_units, active: active}}
    end
  end

  defp get_commit_sha(project_path) do
    case System.cmd("git", ["rev-parse", "HEAD"], cd: project_path, stderr_to_stdout: true) do
      {sha, 0} -> String.trim(sha)
      _ -> nil
    end
  end

  defp maybe_expand_fan_out(state, completed_unit_id) do
    dag = state.dag

    if dag == nil do
      state
    else
      # Find fan-out edge where completed unit is the source
      fan_out_edge =
        Enum.find(dag.edges, fn edge ->
          edge.from == completed_unit_id and edge.fan_out
        end)

      if fan_out_edge do
        # Read beads from the completed unit's output
        output = state.outputs[completed_unit_id]
        beads = if output && output.result, do: output.result["beads"] || [], else: []
        beads = normalize_beads(beads, state.project_path)

        if beads != [] do
          case Orchestrator.FanOut.expand(state.units, dag, completed_unit_id, beads) do
            {:ok, new_units, added_ids} ->
              TreePersistence.save(state.project_path, state.run_id, new_units)
              broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
              %{state | units: new_units}

            {:error, reason} ->
              Logger.warning("Fan-out expansion failed: #{inspect(reason)}")
              state
          end
        else
          state
        end
      else
        state
      end
    end
  end

  # Normalizes a beads list so every element is a map with at least an "id" key.
  # The create-beads agent may output bare ID strings or full bead maps.
  # When IDs are bare strings, hydrates them from .beads/issues.jsonl if available.
  defp normalize_beads(beads, project_path) do
    case beads do
      [first | _] when is_binary(first) ->
        lookup = read_beads_jsonl(project_path)

        Enum.map(beads, fn id ->
          Map.get(lookup, id, %{"id" => id})
        end)

      _ ->
        beads
    end
  end

  defp read_beads_jsonl(project_path) do
    path = Path.join(project_path, ".beads/issues.jsonl")

    case File.read(path) do
      {:ok, content} ->
        content
        |> String.split("\n", trim: true)
        |> Enum.reduce(%{}, fn line, acc ->
          case Jason.decode(line) do
            {:ok, %{"id" => id} = bead} -> Map.put(acc, id, bead)
            _ -> acc
          end
        end)

      {:error, _} ->
        %{}
    end
  end

  defp maybe_create_assessor(state, unit_id) do
    unit = Map.get(state.units, unit_id)
    output = Map.get(state.outputs, unit_id)

    # Only for children of a parent (fan-out children), not from assessor
    if unit && unit.parent && output && output.result &&
       unit.data["from_assessor"] != true do
      case Orchestrator.Assessor.detect_followup_request(output.result) do
        {:followup, items} ->
          assessor_unit = Orchestrator.Assessor.create_assessor_unit(
            unit.parent, unit_id, items
          )
          units = Map.put(state.units, assessor_unit.id, assessor_unit)
          TreePersistence.save(state.project_path, state.run_id, units)
          broadcast_state_change(state, Events.units_added(state.run_id, [assessor_unit.id]))
          %{state | units: units}

        nil ->
          state
      end
    else
      state
    end
  end

  defp maybe_expand_assessor_output(state, unit_id) do
    unit = Map.get(state.units, unit_id)
    output = Map.get(state.outputs, unit_id)

    if unit && unit.type == :assess && output && output.result do
      approved = output.result["approved_items"] || []
      if approved != [] && state.dag do
        {new_units, added_ids} = Orchestrator.Assessor.create_followup_chains(
          unit.parent, unit_id, state.dag, approved
        )
        units = Map.merge(state.units, new_units)
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
        %{state | units: units}
      else
        state
      end
    else
      state
    end
  end

  defp maybe_restart_chain(state, unit_id) do
    output = Map.get(state.outputs, unit_id)
    output_data = if output && output.result, do: output.result, else: %{}

    case ChainRestart.maybe_restart(output_data, unit_id, state.units, state.dag) do
      :no_restart ->
        state

      {:restart, new_units, added_ids, skip_id} ->
        # Skip the sibling cleanup-worktree unit if it's still pending
        units =
          case Map.get(state.units, skip_id) do
            %WorkUnit{status: :pending} = skip_unit ->
              Map.put(state.units, skip_id, WorkUnit.skip(skip_unit))

            _ ->
              state.units
          end

        # Merge new restart chain units
        units = Map.merge(units, new_units)
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
        %{state | units: units}

      :max_restarts_exceeded ->
        Logger.warning("Chain restart max_restarts_exceeded for unit #{unit_id}")
        state
    end
  end

  # Builds the project-specific Docker image after prep-image completes.
  #
  # When a prep-image unit completes successfully, this triggers the Docker build
  # and verification steps. If the build or verification fails, the prep-image
  # unit is marked as failed with the error details.
  defp maybe_build_project_image(state, unit_id) do
    unit = Map.get(state.units, unit_id)

    # Check if this is a completed prep-image unit (or retry of prep-image)
    is_prep_image = unit && unit.status == :completed &&
                    (unit.id == "prep-image" || (unit.data["agent_config"] == "prep-image" && String.contains?(unit.id, "prep-image")))

    if is_prep_image do
      Logger.info("prep-image completed, building project Docker image")

      project_name = Path.basename(state.project_path)
      image_name = ImageManager.project_image_name(project_name)

      with :ok <- ImageManager.build_project_image(state.project_path, project_name),
           :ok <- ProjectImageBuilder.verify_image(image_name, state.project_path) do
        Logger.info("Project image '#{image_name}' built and verified successfully")
        {:ok, state}
      else
        {:error, {:build_failed, exit_code, output}} ->
          error_msg = "Docker build failed (exit #{exit_code}): #{String.slice(output, 0, 500)}"
          Logger.error(error_msg)
          spawn_image_builder_for_prep_image(state, unit_id, unit, error_msg, output)

        {:error, {:verification_failed, failures}} ->
          error_msg = ProjectImageBuilder.format_verification_failures(failures)
          Logger.error("Image verification failed: #{error_msg}")
          full_error = "Image verification failed:\n#{error_msg}"
          spawn_image_builder_for_prep_image(state, unit_id, unit, full_error, full_error)

        {:error, reason} ->
          error_msg = "Image build error: #{inspect(reason)}"
          Logger.error(error_msg)
          spawn_image_builder_for_prep_image(state, unit_id, unit, error_msg, error_msg)
      end
    else
      {:ok, state}
    end
  end

  # Maximum number of retry attempts for prep-image before giving up
  @max_prep_image_retries 3

  # Spawn an image-builder to fix prep-image failures (build or verification errors)
  defp spawn_image_builder_for_prep_image(state, unit_id, unit, error_msg, context) do
    # Count existing retries for this unit (or its retries)
    retry_count = count_retries_for_unit(state.units, unit_id)

    if retry_count >= @max_prep_image_retries do
      # Max retries exceeded - mark as failed and don't spawn another builder
      Logger.error("Max retries (#{@max_prep_image_retries}) exceeded for #{unit_id}, giving up")
      failed_unit = %{unit | status: :failed, error: "#{error_msg}\n\nMax retries exceeded (#{retry_count}/#{@max_prep_image_retries})"}
      units = Map.put(state.units, unit_id, failed_unit)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit_id, failed_unit.error))
      {:ok, %{state | units: units}}
    else
      # Still have retries left - spawn image-builder
      Logger.info("Spawning image-builder for #{unit_id} (attempt #{retry_count + 1}/#{@max_prep_image_retries})")

      # Mark prep-image as failed
      failed_unit = %{unit | status: :failed, error: error_msg}
      units = Map.put(state.units, unit_id, failed_unit)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit_id, error_msg))

    # Create image-builder unit to fix the Dockerfile
    # Chain behind any existing pending/running image-builder to serialize edits
    builder_id = "image-builder-#{unit_id}"
    builder_blocked_by = last_pending_builder_ids(units)

    builder_unit = WorkUnit.new(%{
      id: builder_id,
      title: "Fix Dockerfile for #{unit_id}",
      type: :implement,
      parent: unit.parent,
      blocked_by: builder_blocked_by,
      data: %{
        "agent_config" => "image-builder",
        "context" => context,
        "rebuild_for" => unit_id
      }
    })

    # Create retry unit to rebuild the image after Dockerfile is fixed
    retry_id = "retry-#{unit_id}"
    retry_unit = WorkUnit.new(%{
      id: retry_id,
      title: "Retry #{unit.title || unit_id}",
      type: unit.type,
      parent: unit.parent,
      blocked_by: [builder_id],
      data: unit.data
    })

    # Rewire downstream units: anything blocked by prep-image should now be blocked by the retry
    units =
      Enum.reduce(units, units, fn {id, u}, acc ->
        if unit_id in (u.blocked_by || []) do
          new_blocked = Enum.map(u.blocked_by, fn
            ^unit_id -> retry_id
            other -> other
          end)
          Map.put(acc, id, %{u | blocked_by: new_blocked})
        else
          acc
        end
      end)

      units = Map.merge(units, %{builder_id => builder_unit, retry_id => retry_unit})
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.units_added(state.run_id, [builder_id, retry_id]))

      {:units_added, %{state | units: units}}
    end
  end

  # Count how many times we've retried a unit by looking for retry-* and retry-retry-* etc.
  defp count_retries_for_unit(units, unit_id) do
    # Extract the base unit id (remove retry- prefixes)
    base_id = unit_id
    |> String.replace(~r/^(retry-)+/, "")

    # Count all units that are retries of the base unit
    # retry-prep-image, retry-retry-prep-image, retry-retry-retry-prep-image, etc.
    units
    |> Enum.count(fn {id, _unit} ->
      String.starts_with?(id, "retry-") && id =~ ~r/retry-.*#{Regex.escape(base_id)}$/
    end)
  end

  defp broadcast_state_change(%{pubsub: nil}, _event), do: :ok

  defp broadcast_state_change(state, event) do
    project_id = Path.basename(state.project_path)

    Phoenix.PubSub.broadcast(
      state.pubsub,
      "pipeline:#{project_id}",
      {:pipeline_event, state.run_id, event}
    )
  end

  # Returns a list of IDs of pending/running image-builder units that the
  # new builder should wait on. This serializes Dockerfile edits.
  defp last_pending_builder_ids(units) do
    builders =
      units
      |> Map.values()
      |> Enum.filter(fn u ->
        u.data["agent_config"] == "image-builder" and u.status in [:pending, :running]
      end)

    case builders do
      [] ->
        []

      builders ->
        # Find the tail of the chain: the builder whose ID is NOT referenced
        # in any other builder's blocked_by. That's the last one to run.
        blocked_ids = builders |> Enum.flat_map(& &1.blocked_by) |> MapSet.new()

        tail =
          Enum.find(builders, hd(builders), fn b ->
            not MapSet.member?(blocked_ids, b.id)
          end)

        [tail.id]
    end
  end

  defp build_concurrency_limits(state) do
    case state.dag do
      %{parallel_groups: groups} when is_map(groups) and map_size(groups) > 0 ->
        Map.new(groups, fn {_id, config} -> {config.entry_node, config.max_concurrency} end)
      _ ->
        %{}
    end
  end

  defp blackboard_for_project(state) do
    project_id = Path.basename(state.project_path)
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :blackboard}) do
      [{bb_pid, _}] -> bb_pid
      _ -> nil
    end
  end

  # Test helpers - expose private functions for testing
  # Only available in test environment
  if Mix.env() == :test do
    @doc """
    Test helper: Calls real unit completion handler.
    """
    def test_handle_unit_completion(state, container_id, unit_id, result) do
      handle_unit_completion(state, container_id, unit_id, result)
    end

    @doc """
    Test helper: Calls terminate/2 directly.
    """
    def test_terminate(reason, state) do
      terminate(reason, state)
    end

    @doc """
    Test helper: Calls real broadcast function.
    """
    def test_broadcast_state_change(state, event) do
      broadcast_state_change(state, event)
    end

    @doc """
    Test helper: Calls spawn_unit.
    """
    def test_spawn_unit(state, unit) do
      spawn_unit(state, unit)
    end

    @doc """
    Test helper: Calls maybe_restart_chain.
    """
    def test_maybe_restart_chain(state, unit_id) do
      maybe_restart_chain(state, unit_id)
    end
  end
end
