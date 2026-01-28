defmodule Orchestrator.PipelineExecutor do
  @moduledoc """
  Executes pipelines using a graph-based execution model.

  ## Architecture

  The executor uses an `ExecutionGraph` to track pipeline state. This graph:
  - Starts from a DAG template loaded from the design document
  - Tracks each node's execution status (pending, running, completed, failed)
  - Supports dynamic expansion for recovery (e.g., adding image-builder nodes on failure)

  ## Execution Flow

  1. On init, creates an ExecutionGraph from the DAG template
  2. Finds runnable nodes (pending nodes whose predecessors are complete)
  3. Spawns agents for runnable nodes, tracking them in `active_nodes`
  4. On agent completion, marks nodes complete and advances to next runnable nodes
  5. Handles fan-out (parallel execution) and fan-in (waiting for all branches)

  ## Recovery

  When an agent fails due to a missing tool:
  1. The failed node is marked in the graph
  2. A recovery path is added: failed -> image-builder -> retry
  3. After image rebuild, the retry node re-executes the failed step

  ## State

  Key state fields:
  - `graph`: The ExecutionGraph tracking all nodes and their states
  - `active_nodes`: Map of currently executing nodes to their container IDs
  - `status`: Overall pipeline status derived from the graph
  """

  use GenServer
  require Logger

  alias Orchestrator.{Events, ExecutionGraph, ParallelGroup, ProjectImageBuilder, SandboxSupervisor}
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  defstruct [
    :project_path,
    :design_doc,
    :run_id,
    :graph,              # ExecutionGraph for parallel execution
    :supervisor,
    :pubsub,
    :max_workers,
    :rebuild_task,
    :failed_node,
    status: :running,
    active_nodes: %{},    # %{exec_node_id => container_id} for parallel execution
    node_outputs: %{},
    worker_outputs: %{},
    active_workers: %{},
    pending_beads: [],
    completed_beads: []   # Tracks completed beads during fan-out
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
  @spec check_for_missing_tool_on_failure(String.t(), String.t()) :: {:missing_tool, String.t(), String.t()} | nil
  def check_for_missing_tool_on_failure(project_path, node_type) do
    case read_node_output(project_path, node_type) do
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
    req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])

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
  Starts an async image rebuild task and transitions to :rebuilding state.

  This spawns a Task that calls ProjectImageBuilder.build_with_retry and
  stores the task reference in state so we can handle the result.

  The failed_node_type parameter identifies which node type failed.
  """
  @spec start_image_rebuild(%__MODULE__{}, String.t(), String.t(), String.t()) :: {:noreply, %__MODULE__{}}
  def start_image_rebuild(state, tool, context, failed_node_type) do
    Logger.info("Starting image rebuild for missing tool: #{tool}")

    # Broadcast state change (graph is already persisted)
    broadcast_state_change(state, {:rebuilding, tool, context})

    # Spawn async task for image building
    project_name = Path.basename(state.project_path)

    task =
      Task.async(fn ->
        ProjectImageBuilder.build_with_retry(
          state.supervisor,
          state.project_path,
          project_name,
          max_retries: 3
        )
      end)

    new_state = %{
      state
      | status: :rebuilding,
        rebuild_task: task,
        failed_node: failed_node_type
    }

    {:noreply, new_state}
  end

  @doc """
  Builds the context prompt to inject into a node's agent prompt.
  """
  @spec build_context_prompt(map()) :: String.t()
  def build_context_prompt(state) do
    if map_size(state.node_outputs) == 0 do
      # First node - provide design doc
      """
      [Pipeline context]
      Design document: #{state.design_doc}

      """
    else
      # Subsequent node - provide previous outputs
      outputs_text =
        state.node_outputs
        |> Enum.map(fn {node_id, output} ->
          "- #{node_id}: #{Jason.encode!(output)}"
        end)
        |> Enum.join("\n")

      """
      [Pipeline context]
      Design document: #{state.design_doc}
      Previous step outputs:
      #{outputs_text}

      """
    end
  end

  @doc """
  Reads the output file for a completed node.
  """
  @spec read_node_output(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read_node_output(project_path, node_id) do
    path = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs", "#{node_id}.json"])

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
  @spec read_worker_output(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read_worker_output(project_path, bead_id) do
    path = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs", "worker-#{bead_id}.json"])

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
    max_workers = Keyword.get(opts, :max_workers, 3)
    supervisor = Keyword.get(opts, :supervisor, SandboxSupervisor)
    pubsub = Keyword.get(opts, :pubsub)

    # Capture current HEAD SHA
    commit_sha = get_head_sha(project_path)

    # Load DAG template and create ExecutionGraph
    dag = Orchestrator.DAG.load(project_path)
    graph = ExecutionGraph.from_template(dag,
      template_source: design_doc,
      commit_sha: commit_sha
    )

    # Ensure runs directory exists and persist initial graph state
    runs_dir = Path.join([project_path, ".i-love-you-3000", "runs"])
    File.mkdir_p!(runs_dir)
    :ok = GraphPersistence.save(project_path, graph)

    # Register with PipelineRegistry for lookup by run_id
    Registry.register(Orchestrator.PipelineRegistry, graph.id, %{
      project_path: project_path,
      design_doc: design_doc
    })

    # Ensure pipeline outputs directory exists
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs"])
    File.mkdir_p!(outputs_dir)

    state = %__MODULE__{
      project_path: project_path,
      design_doc: design_doc,
      run_id: graph.id,
      graph: graph,
      supervisor: supervisor,
      pubsub: pubsub,
      max_workers: max_workers
    }

    # Subscribe to sandbox events if pubsub configured
    if pubsub do
      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub, "sandbox:#{project_id}")
    end

    # Start first runnable node (async to not block init)
    send(self(), :start_next_runnable)

    {:ok, state}
  end

  @impl true
  def handle_call(:get_state, _from, state) do
    # Derive current_node and completed_nodes from graph for backward compatibility with tests/UI
    current_node = derive_current_node(state)
    completed_nodes = derive_completed_nodes(state)

    public_state = %{
      run_id: state.run_id,
      design_doc: state.design_doc,
      current_node: current_node,
      completed_nodes: completed_nodes,
      status: state.status,
      max_workers: state.max_workers,
      node_outputs: state.node_outputs,
      worker_outputs: state.worker_outputs,
      active_workers: state.active_workers,
      pending_beads: state.pending_beads,
      rebuild_task: state.rebuild_task,
      failed_node: state.failed_node,
      graph: state.graph,
      active_nodes: state.active_nodes
    }

    {:reply, public_state, state}
  end

  @impl true
  def handle_call({:retry_work_unit, group_id, unit_id}, _from, state) do
    case get_in(state.graph.parallel_groups, [group_id, Access.key(:work_units), unit_id]) do
      nil ->
        {:reply, {:error, :unit_not_found}, state}

      %{status: :failed} ->
        graph = update_in(
          state.graph.parallel_groups[group_id],
          &ParallelGroup.retry_unit(&1, unit_id)
        )

        state = %{state | graph: graph}

        # Persist the updated graph
        :ok = GraphPersistence.save(state.project_path, graph)

        # Schedule work units if we're in parallel_group status
        state = if state.status == :parallel_group do
          schedule_work_units(state, group_id)
        else
          state
        end

        {:reply, :ok, state}

      _ ->
        {:reply, {:error, :unit_not_failed}, state}
    end
  end

  # Derives the current node type from the graph (for backward compat)
  defp derive_current_node(%{active_nodes: active_nodes, graph: graph}) when map_size(active_nodes) > 0 do
    # Get the first active node's type
    {exec_id, _container_id} = Enum.at(active_nodes, 0)
    node = ExecutionGraph.get_node(graph, exec_id)
    node && node.node_type
  end

  defp derive_current_node(_state), do: nil

  # Derives the list of completed node types from the graph (for backward compat)
  defp derive_completed_nodes(%{graph: graph}) when not is_nil(graph) do
    graph.nodes
    |> Map.values()
    |> Enum.filter(fn node -> node.status == :completed end)
    |> Enum.map(fn node -> node.node_type end)
    |> Enum.uniq()
  end

  defp derive_completed_nodes(_state), do: []

  @impl true
  def handle_cast(:approve_checkpoint, %{status: :paused} = state) do
    # Resume by starting next node (graph-aware)
    advance_to_next(state)
    {:noreply, %{state | status: :running}}
  end

  def handle_cast(:approve_checkpoint, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast(:abort, state) do
    # Stop all agents in active_nodes (graph-based)
    Enum.each(state.active_nodes, fn {_node_id, container_id} ->
      SandboxSupervisor.stop_container(state.supervisor, container_id)
    end)

    # Mark graph as failed and persist
    new_graph = if state.graph do
      # Mark any running nodes as failed
      Enum.reduce(state.graph.nodes, state.graph, fn {node_id, node}, graph ->
        if node.status == :running do
          ExecutionGraph.mark_failed(graph, node_id, :aborted)
        else
          graph
        end
      end)
    else
      state.graph
    end

    if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)

    broadcast_state_change(state, :aborted)

    {:stop, :normal, %{state | status: :failed, graph: new_graph}}
  end

  @impl true
  def handle_info(:start_next_runnable, state) do
    case ExecutionGraph.next_runnable(state.graph) do
      [] ->
        # No runnable nodes - check if pipeline is done
        handle_pipeline_done(state)

      [node | _] ->
        # Start the first runnable node
        case start_execution_node(state, node) do
          {:ok, container_id, new_graph} ->
            # Persist updated graph
            :ok = GraphPersistence.save(state.project_path, new_graph)

            # Track in active_nodes
            active_nodes = Map.put(state.active_nodes, node.id, container_id)

            new_state = %{state |
              graph: new_graph,
              active_nodes: active_nodes
            }

            broadcast_state_change(new_state, {:node_started, node.id, node.node_type})
            {:noreply, new_state}

          {:error, reason} ->
            Logger.error("Failed to start node #{node.id}: #{inspect(reason)}")
            # Mark node as failed in graph
            new_graph = ExecutionGraph.mark_failed(state.graph, node.id, reason)
            :ok = GraphPersistence.save(state.project_path, new_graph)

            broadcast_state_change(state, {:node_failed, node.id, node.node_type, reason})
            {:noreply, %{state | graph: new_graph, status: :failed}}
        end
    end
  end

  # Handle worker completion during fan-out mode
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
        %{status: :fan_out} = state
      ) do
    # Find which bead this worker was handling
    case find_bead_by_container(state.active_workers, agent_id) do
      {:ok, bead_id} ->
        handle_bead_completion(state, bead_id, agent_id)

      :error ->
        {:noreply, state}
    end
  end

  # Graph-based completion handler - matches when container is in active_nodes
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
        %{active_nodes: active_nodes} = state
      )
      when map_size(active_nodes) > 0 do
    case handle_graph_node_completion(state, agent_id) do
      {:noreply, _new_state} = result ->
        result

      :not_found ->
        # Not in active_nodes - fall through to legacy handler behavior
        # This shouldn't happen in normal operation but provides safety
        {:noreply, state}
    end
  end

  # Graph-based failure handler - matches when container is in active_nodes
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}},
        %{active_nodes: active_nodes} = state
      )
      when map_size(active_nodes) > 0 and
             subtype in ["error_max_turns", "error_during_execution"] do
    case find_exec_node_by_container(active_nodes, agent_id) do
      {:ok, exec_node_id} ->
        # Found in active_nodes - use graph-based failure handling
        handle_graph_node_failure(state, exec_node_id, subtype)

      :error ->
        # Container not tracked - ignore
        {:noreply, state}
    end
  end

  # Handle work unit completion messages from sandbox (parallel group mode)
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
        %{status: :parallel_group} = state
      ) do
    # Check if this is a work unit completion
    case find_work_unit_by_container(state.graph, agent_id) do
      nil ->
        # Not a work unit - ignore
        {:noreply, state}

      {_group_id, _unit} ->
        handle_work_unit_completion(state, agent_id)
    end
  end

  # Handle work unit failure (parallel group mode)
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}},
        %{status: :parallel_group} = state
      )
      when subtype in ["error_max_turns", "error_during_execution"] do
    case find_work_unit_by_container(state.graph, agent_id) do
      nil ->
        {:noreply, state}

      {group_id, unit} ->
        handle_work_unit_failure(state, group_id, unit, subtype)
    end
  end

  @impl true
  def handle_info({:sandbox_output, _agent_id, _output}, state) do
    # Ignore other sandbox output
    {:noreply, state}
  end

  # Handle agent stopped event - agent exited without sending a result message
  # This happens when the agent writes to output file and exits (e.g., missing_tool protocol)
  @impl true
  def handle_info({:agent_stopped, container_id}, %{active_nodes: active_nodes} = state)
      when map_size(active_nodes) > 0 do
    # Graph-based execution: check if this container is in active_nodes
    case find_exec_node_by_container(active_nodes, container_id) do
      {:ok, exec_node_id} ->
        Logger.info("Agent stopped for graph node #{exec_node_id}, checking output file")
        node = ExecutionGraph.get_node(state.graph, exec_node_id)

        # Read output file to check for missing_tool or success
        case read_node_output(state.project_path, node.node_type) do
          {:ok, output} ->
            case detect_missing_tool(output) do
              {:missing_tool, tool, context} = missing_info ->
                Logger.warning("Agent reported missing tool in output: #{tool}")

                # Mark node as failed with missing_tool error
                new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, missing_info)
                new_graph = ExecutionGraph.add_recovery_path(new_graph, exec_node_id, :missing_tool)

                # Remove from active_nodes
                new_active = Map.delete(state.active_nodes, exec_node_id)

                # Persist and trigger rebuild
                :ok = GraphPersistence.save(state.project_path, new_graph)
                handle_missing_tool(state, missing_info)
                start_graph_image_rebuild(%{state | graph: new_graph, active_nodes: new_active}, exec_node_id, tool, context)

              nil ->
                # Check if output indicates success
                if output["status"] == "success" do
                  # Treat as successful completion
                  handle_graph_node_completion(state, container_id)
                else
                  # Unknown failure - mark as failed
                  Logger.warning("Agent stopped without result message or missing_tool, marking as failed")
                  new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, {:error, :agent_stopped_unexpectedly})
                  new_active = Map.delete(state.active_nodes, exec_node_id)
                  :ok = GraphPersistence.save(state.project_path, new_graph)

                  broadcast_state_change(%{state | graph: new_graph}, :node_failed)
                  {:noreply, %{state | graph: new_graph, active_nodes: new_active, status: :failed}}
                end
            end

          {:error, _} ->
            # No output file - treat as failure
            Logger.warning("Agent stopped with no output file, marking as failed")
            new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, {:error, :no_output})
            new_active = Map.delete(state.active_nodes, exec_node_id)
            :ok = GraphPersistence.save(state.project_path, new_graph)

            broadcast_state_change(%{state | graph: new_graph}, :node_failed)
            {:noreply, %{state | graph: new_graph, active_nodes: new_active, status: :failed}}
        end

      :error ->
        # Container not tracked - ignore
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:agent_stopped, _container_id}, state) do
    # Ignore stopped events for agents we're not tracking
    {:noreply, state}
  end

  # Handle Task completion for image rebuild
  @impl true
  def handle_info({ref, result}, %{rebuild_task: %Task{ref: task_ref}} = state)
      when ref == task_ref do
    # Demonitor and flush the DOWN message
    Process.demonitor(ref, [:flush])

    handle_rebuild_result(state, result)
  end

  # Handle Task crash for image rebuild
  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{rebuild_task: %Task{ref: task_ref}} = state)
      when ref == task_ref do
    Logger.error("Image rebuild task crashed: #{inspect(reason)}")
    handle_rebuild_result(state, {:error, {:task_crashed, reason}})
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private functions


  defp start_execution_node(state, %ExecutionGraph.Node{} = node) do
    context = build_context_prompt(state)

    case SandboxSupervisor.spawn_worker(
           state.supervisor,
           project_id: Path.basename(state.project_path),
           codebase_path: state.project_path,
           bead_id: "pipeline-#{state.graph.id}-#{node.id}",
           bead_title: node.node_type,
           agent_config: node.agent_config,
           context_prompt: context,
           env: []
         ) do
      {:ok, container} ->
        new_graph = ExecutionGraph.mark_running(state.graph, node.id, container.id)
        {:ok, container.id, new_graph}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp handle_pipeline_done(state) do
    case ExecutionGraph.status(state.graph) do
      :completed ->
        broadcast_state_change(state, :completed)
        {:noreply, %{state | status: :completed}}

      :failed ->
        :ok = GraphPersistence.save(state.project_path, state.graph)
        broadcast_state_change(state, :failed)
        {:noreply, %{state | status: :failed}}

      _ ->
        # Still pending but nothing runnable - shouldn't happen
        Logger.warning("No runnable nodes but graph not complete/failed")
        {:noreply, state}
    end
  end

  defp handle_fan_out(state, node_type, fan_out_target_node_id) do
    case Map.get(state.node_outputs, node_type) do
      %{"beads" => beads} when is_list(beads) and length(beads) > 0 ->
        # Start fan-out with bead list
        Logger.info("Fan-out: #{length(beads)} beads to process")

        # Mark the target node as running (uses "fan-out" as pseudo container ID)
        new_graph = if fan_out_target_node_id do
          ExecutionGraph.mark_running(state.graph, fan_out_target_node_id, "fan-out")
        else
          state.graph
        end

        # Persist the updated graph
        :ok = GraphPersistence.save(state.project_path, new_graph)

        # Take up to max_workers beads to start
        {to_start, pending} = Enum.split(beads, state.max_workers)

        # Spawn workers for initial batch
        active_workers = spawn_bead_workers(state, to_start)

        new_state = %{
          state
          | graph: new_graph,
            active_workers: active_workers,
            pending_beads: pending,
            status: :fan_out
        }

        broadcast_state_change(new_state, {:fan_out_started, length(beads)})
        {:noreply, new_state}

      _ ->
        Logger.warning("Fan-out node has no beads output, advancing")
        advance_to_next(state)
        {:noreply, state}
    end
  end

  defp advance_to_next(_state) do
    send(self(), :start_next_runnable)
  end

  defp spawn_bead_workers(state, bead_ids) do
    Enum.reduce(bead_ids, %{}, fn bead_id, acc ->
      case spawn_bead_worker(state, bead_id) do
        {:ok, container_id} -> Map.put(acc, bead_id, container_id)
        {:error, _} -> acc
      end
    end)
  end

  defp spawn_bead_worker(state, bead_id) do
    context = """
    [Pipeline context]
    Assigned bead: #{bead_id}

    """

    case SandboxSupervisor.spawn_worker(
           state.supervisor,
           project_id: Path.basename(state.project_path),
           codebase_path: state.project_path,
           bead_id: bead_id,
           bead_title: "Execute bead #{bead_id}",
           agent_config: "worker",
           context_prompt: context,
           env: []
         ) do
      {:ok, container} ->
        broadcast_state_change(state, {:worker_started, bead_id})
        {:ok, container.id}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp find_bead_by_container(active_workers, container_id) do
    case Enum.find(active_workers, fn {_bead, cid} -> cid == container_id end) do
      {bead_id, _} -> {:ok, bead_id}
      nil -> :error
    end
  end

  defp handle_bead_completion(state, bead_id, _container_id) do
    Logger.info("Bead #{bead_id} completed")

    # Capture worker output
    worker_outputs = capture_worker_output(state, bead_id)

    # Remove from active
    active = Map.delete(state.active_workers, bead_id)
    completed = [bead_id | state.completed_beads]

    # Start next pending bead if any
    {active, pending} =
      case state.pending_beads do
        [next_bead | rest] ->
          case spawn_bead_worker(state, next_bead) do
            {:ok, new_container_id} ->
              {Map.put(active, next_bead, new_container_id), rest}

            {:error, _} ->
              {active, rest}
          end

        [] ->
          {active, []}
      end

    new_state = %{
      state
      | active_workers: active,
        pending_beads: pending,
        completed_beads: completed,
        worker_outputs: worker_outputs
    }

    # Check if all beads done
    if map_size(active) == 0 and length(pending) == 0 do
      Logger.info("All beads completed, advancing to next node")
      # Aggregate worker outputs into node_outputs before advancing
      node_outputs = Map.put(state.node_outputs, "workers", worker_outputs)
      final_state = %{new_state | status: :running, node_outputs: node_outputs}
      advance_to_next(final_state)
      {:noreply, final_state}
    else
      {:noreply, new_state}
    end
  end

  defp handle_rebuild_result(state, :ok) do
    Logger.info("Image rebuild successful, restarting node: #{state.failed_node}")

    # Broadcast state change
    broadcast_state_change(state, :rebuild_complete)

    # Graph-based recovery: The image was built by ProjectImageBuilder.build_with_retry,
    # NOT by running the image-builder node through the graph. We need to mark the
    # image-builder node as completed so next_runnable returns the retry node.
    new_graph = mark_image_builder_completed(state.graph, state.failed_node)

    # Persist updated graph if changed
    if new_graph != state.graph do
      :ok = GraphPersistence.save(state.project_path, new_graph)
    end

    # Clear rebuild state
    new_state = %{
      state
      | status: :running,
        rebuild_task: nil,
        failed_node: nil,
        graph: new_graph
    }

    # Trigger next runnable (will be the retry node)
    send(self(), :start_next_runnable)

    {:noreply, new_state}
  end

  defp handle_rebuild_result(state, {:error, reason}) do
    Logger.error("Image rebuild failed: #{inspect(reason)}")

    new_state = %{
      state
      | status: :failed,
        rebuild_task: nil,
        failed_node: nil
    }

    broadcast_state_change(state, {:rebuild_failed, reason})

    {:noreply, new_state}
  end

  # Find and mark the image-builder node (successor of failed_node) as completed
  defp mark_image_builder_completed(graph, failed_node_id) do
    # Find edge from failed node to image-builder
    case Enum.find(graph.edges, fn e -> e.from == failed_node_id end) do
      %{to: image_builder_id} when not is_nil(image_builder_id) ->
        # Verify it's actually an image-builder node
        case ExecutionGraph.get_node(graph, image_builder_id) do
          %{node_type: "image-builder"} ->
            ExecutionGraph.mark_completed(graph, image_builder_id, %{
              "status" => "success",
              "message" => "Image rebuilt successfully"
            })

          _ ->
            # Not an image-builder node - shouldn't happen, but don't crash
            Logger.warning("Expected image-builder node after #{failed_node_id}, got something else")
            graph
        end

      _ ->
        # No successor found - shouldn't happen after add_recovery_path
        Logger.warning("No successor found for failed node #{failed_node_id}")
        graph
    end
  end

  defp capture_worker_output(state, bead_id) do
    case read_worker_output(state.project_path, bead_id) do
      {:ok, output} ->
        Map.put(state.worker_outputs, bead_id, output)

      {:error, _} ->
        # Worker didn't write output - record minimal completion info
        Map.put(state.worker_outputs, bead_id, %{"bead_id" => bead_id, "status" => "complete"})
    end
  end

  @doc """
  Finds the execution node ID from a container ID.

  Used by the graph-based completion handler to look up which exec_node
  corresponds to a completing container.
  """
  @spec find_exec_node_by_container(map(), String.t()) :: {:ok, String.t()} | :error
  def find_exec_node_by_container(active_nodes, container_id) do
    case Enum.find(active_nodes, fn {_exec_id, cid} -> cid == container_id end) do
      {exec_id, _} -> {:ok, exec_id}
      nil -> :error
    end
  end

  @doc """
  Captures node output by node_type (not exec_id).

  Output files are stored by node_type (e.g., "step-1.json"), not by execution ID.
  This helper reads the output for a specific node_type.
  """
  @spec capture_node_output_by_type(map(), String.t()) :: map()
  def capture_node_output_by_type(state, node_type) do
    case read_node_output(state.project_path, node_type) do
      {:ok, output} -> output
      {:error, _} -> %{}
    end
  end

  # Handles graph-based node completion
  defp handle_graph_node_completion(state, container_id) do
    case find_exec_node_by_container(state.active_nodes, container_id) do
      {:ok, exec_node_id} ->
        # Get the node from the graph
        node = ExecutionGraph.get_node(state.graph, exec_node_id)

        # Capture output by node_type (file key is node_type, not exec_id)
        output = capture_node_output_by_type(state, node.node_type)

        # Check if agent reported missing_tool in output (even though it exited cleanly)
        case detect_missing_tool(output) do
          {:missing_tool, tool, context} = missing_info ->
            # Agent reported missing tool - trigger rebuild instead of advancing
            Logger.warning("Agent reported missing tool in output: #{tool}")

            # Mark node as failed with missing_tool error
            new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, missing_info)
            new_graph = ExecutionGraph.add_recovery_path(new_graph, exec_node_id, :missing_tool)

            # Remove from active_nodes
            new_active = Map.delete(state.active_nodes, exec_node_id)

            # Persist and trigger rebuild
            :ok = GraphPersistence.save(state.project_path, new_graph)
            handle_missing_tool(state, missing_info)
            start_graph_image_rebuild(%{state | graph: new_graph, active_nodes: new_active}, exec_node_id, tool, context)

          nil ->
            # No missing tool - proceed normally
            # Mark the node as completed in the graph
            new_graph = ExecutionGraph.mark_completed(state.graph, exec_node_id, output)

            # Remove from active_nodes
            new_active_nodes = Map.delete(state.active_nodes, exec_node_id)

            # Persist the updated graph
            :ok = GraphPersistence.save(state.project_path, new_graph)

            # Update node_outputs for context building in future nodes
            new_node_outputs = Map.put(state.node_outputs, node.node_type, output)

            new_state = %{state |
              graph: new_graph,
              active_nodes: new_active_nodes,
              node_outputs: new_node_outputs
            }

            # Check if this is a producer node that feeds into a parallel group
            if node.produces_work do
              case find_parallel_group_for_producer(new_graph, exec_node_id) do
                nil ->
                  # No parallel group - check for fan-out or normal advance
                  handle_post_completion_routing(new_state, exec_node_id, node.node_type)

                group_id ->
                  # Activate parallel group with items from producer output
                  handle_producer_completion(new_state, group_id, output)
              end
            else
              # Check if this node has a fan-out edge
              handle_post_completion_routing(new_state, exec_node_id, node.node_type)
            end
        end

      :error ->
        :not_found
    end
  end

  # Graph-based failure handling
  defp handle_graph_node_failure(state, exec_node_id, error_subtype) do
    node = ExecutionGraph.get_node(state.graph, exec_node_id)

    # Check for missing_tool in output
    case capture_node_output_by_type(state, node.node_type) |> detect_missing_tool() do
      {:missing_tool, tool, context} = missing_info ->
        # Mark node as failed with missing_tool error
        new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, missing_info)

        # Add recovery path to the graph
        new_graph = ExecutionGraph.add_recovery_path(new_graph, exec_node_id, :missing_tool)

        # Remove from active_nodes (it failed)
        new_active = Map.delete(state.active_nodes, exec_node_id)

        # Persist
        :ok = GraphPersistence.save(state.project_path, new_graph)

        # Update requirements.txt for the rebuild
        handle_missing_tool(state, missing_info)

        # Start image rebuild
        start_graph_image_rebuild(%{state | graph: new_graph, active_nodes: new_active}, exec_node_id, tool, context)

      nil ->
        # Not a missing tool - mark as failed and continue
        new_graph = ExecutionGraph.mark_failed(state.graph, exec_node_id, {:error, error_subtype})
        new_active = Map.delete(state.active_nodes, exec_node_id)
        :ok = GraphPersistence.save(state.project_path, new_graph)

        broadcast_state_change(state, {:node_failed, node.id, node.node_type, error_subtype})
        {:noreply, %{state | graph: new_graph, active_nodes: new_active, status: :failed}}
    end
  end

  defp start_graph_image_rebuild(state, failed_exec_node_id, tool, context) do
    Logger.info("Starting image rebuild for missing tool: #{tool}")

    # Broadcast state change (graph is already persisted with recovery path)
    broadcast_state_change(state, {:rebuilding, tool, context})

    # Spawn async task for image building
    project_name = Path.basename(state.project_path)

    task =
      Task.async(fn ->
        ProjectImageBuilder.build_with_retry(
          state.supervisor,
          state.project_path,
          project_name,
          max_retries: 3
        )
      end)

    new_state = %{
      state
      | status: :rebuilding,
        rebuild_task: task,
        failed_node: failed_exec_node_id
    }

    {:noreply, new_state}
  end

  defp get_head_sha(project_path) do
    case System.cmd("git", ["rev-parse", "HEAD"], cd: project_path, stderr_to_stdout: true) do
      {sha, 0} -> String.trim(sha)
      _ -> nil
    end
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

  # -------------------------------------------------------------------
  # Parallel Group Scheduling
  # -------------------------------------------------------------------

  # Handles post-completion routing: fan-out or normal advance.
  defp handle_post_completion_routing(state, exec_node_id, node_type) do
    edge = Enum.find(state.graph.edges, &(&1.from == exec_node_id))

    if edge && edge.fan_out do
      # Fan-out: spawn parallel workers for beads (legacy mode)
      handle_fan_out(state, node_type, edge.to)
    else
      # Normal: trigger next runnable node
      send(self(), :start_next_runnable)
      {:noreply, state}
    end
  end

  @doc """
  Finds the parallel group that a producer node feeds into.

  A producer feeds into a parallel group if:
  - The producer has an edge to a node
  - That node has a parallel_group attribute
  """
  @spec find_parallel_group_for_producer(ExecutionGraph.t(), String.t()) :: String.t() | nil
  def find_parallel_group_for_producer(%ExecutionGraph{} = graph, producer_exec_id) do
    # Find edge from producer
    case Enum.find(graph.edges, &(&1.from == producer_exec_id)) do
      nil -> nil
      edge ->
        # Get the target node
        case ExecutionGraph.get_node(graph, edge.to) do
          nil -> nil
          target_node -> target_node.parallel_group
        end
    end
  end

  # Handles producer node completion by activating its parallel group.
  # Producer output should have an "items" field containing a list of
  # %{id: ..., data: ...} maps.
  defp handle_producer_completion(state, group_id, output) do
    items = extract_work_items(output)

    if items == [] do
      Logger.warning("Producer completed with no items, advancing to next node")
      send(self(), :start_next_runnable)
      {:noreply, state}
    else
      Logger.info("Activating parallel group #{group_id} with #{length(items)} items")

      # Activate the parallel group with work items
      new_graph = ExecutionGraph.activate_parallel_group(state.graph, group_id, items)

      # Persist the updated graph
      :ok = GraphPersistence.save(state.project_path, new_graph)

      new_state = %{state |
        graph: new_graph,
        status: :parallel_group
      }

      # Start scheduling work units
      new_state = schedule_work_units(new_state, group_id)
      {:noreply, new_state}
    end
  end

  # Extracts work items from producer output.
  # Looks for "items" key containing a list of maps with "id" and "data" fields.
  defp extract_work_items(output) do
    case Map.get(output, "items") do
      nil -> []
      items when is_list(items) ->
        Enum.map(items, fn item ->
          %{
            id: Map.get(item, "id") || Map.get(item, :id),
            data: Map.get(item, "data") || Map.get(item, :data) || %{}
          }
        end)
        |> Enum.filter(fn item -> item.id != nil end)
      _ -> []
    end
  end

  # Schedules work units for a parallel group respecting max_concurrency.
  # Gets runnable units from ParallelGroup.next_runnable/1 and spawns agents for each.
  defp schedule_work_units(state, group_id) do
    case Map.get(state.graph.parallel_groups, group_id) do
      nil ->
        Logger.warning("Parallel group #{group_id} not found")
        state

      group ->
        runnable = ParallelGroup.next_runnable(group)

        if runnable == [] do
          # No runnable units - check if group is complete
          check_group_completion_internal(state, group_id)
        else
          # Spawn agents for runnable units
          Enum.reduce(runnable, state, fn unit, acc_state ->
            spawn_work_unit(acc_state, group_id, unit)
          end)
        end
    end
  end

  # Spawns an agent for a work unit in a parallel group.
  defp spawn_work_unit(state, group_id, unit) do
    group = Map.get(state.graph.parallel_groups, group_id)

    # Find the node config for the unit's current node
    node_config = find_node_config_by_type(state.graph, unit.current_node)

    if node_config == nil do
      Logger.error("No node config found for #{unit.current_node}")
      state
    else
      # Build context for the work unit
      context = build_work_unit_context(state, unit)

      case SandboxSupervisor.spawn_worker(
             state.supervisor,
             project_id: Path.basename(state.project_path),
             codebase_path: state.project_path,
             bead_id: "#{state.run_id}-#{group_id}-#{unit.id}",
             bead_title: "#{unit.current_node} - #{unit.id}",
             agent_config: node_config.agent_config,
             context_prompt: context,
             env: []
           ) do
        {:ok, container} ->
          # Update group with started unit
          new_group = ParallelGroup.start_unit(group, unit.id, container.id)
          new_parallel_groups = Map.put(state.graph.parallel_groups, group_id, new_group)
          new_graph = %{state.graph | parallel_groups: new_parallel_groups}

          # Persist the updated graph
          :ok = GraphPersistence.save(state.project_path, new_graph)

          # Broadcast event
          broadcast_state_change(state, Events.work_unit_started(
            state.run_id, group_id, unit.id, unit.current_node, container.id
          ))

          %{state | graph: new_graph}

        {:error, reason} ->
          Logger.error("Failed to spawn work unit #{unit.id}: #{inspect(reason)}")
          # Mark unit as failed - need to start it first then fail it
          # (WorkUnit.fail requires :running status)
          new_group = group
            |> ParallelGroup.start_unit(unit.id, "spawn-failed")
            |> ParallelGroup.fail_unit(unit.id, inspect(reason))
          new_parallel_groups = Map.put(state.graph.parallel_groups, group_id, new_group)
          new_graph = %{state.graph | parallel_groups: new_parallel_groups}

          :ok = GraphPersistence.save(state.project_path, new_graph)

          broadcast_state_change(state, Events.work_unit_finished(
            state.run_id, group_id, unit.id, :failed
          ))

          %{state | graph: new_graph}
      end
    end
  end

  # Finds a node config by its node_type in the execution graph.
  defp find_node_config_by_type(%ExecutionGraph{nodes: nodes}, node_type) do
    nodes
    |> Map.values()
    |> Enum.find(&(&1.node_type == node_type))
  end

  # Builds context prompt for a work unit.
  defp build_work_unit_context(state, unit) do
    """
    [Pipeline context]
    Design document: #{state.design_doc}
    Work unit ID: #{unit.id}
    Work unit data: #{Jason.encode!(unit.data)}

    Previous step outputs:
    #{format_node_outputs(state.node_outputs)}

    """
  end

  defp format_node_outputs(outputs) when map_size(outputs) == 0, do: "(none)"

  defp format_node_outputs(outputs) do
    outputs
    |> Enum.map(fn {node_id, output} -> "- #{node_id}: #{Jason.encode!(output)}" end)
    |> Enum.join("\n")
  end

  # Handles work unit completion.
  # When an agent completes, determines if the unit should:
  # - Advance to next node in the group (re-queue as pending)
  # - Complete (if at exit node)
  # - Fail (if agent failed)
  defp handle_work_unit_completion(state, container_id) do
    # Find which group and unit this container belongs to
    case find_work_unit_by_container(state.graph, container_id) do
      nil ->
        Logger.warning("Work unit not found for container #{container_id}")
        {:noreply, state}

      {group_id, unit} ->
        group = Map.get(state.graph.parallel_groups, group_id)

        # Read output for this work unit
        output = read_work_unit_output(state.project_path, unit.id)

        if unit.current_node == group.exit_node do
          # Unit completed the group
          handle_unit_exit(state, group_id, unit, output)
        else
          # Unit needs to advance to next node
          handle_unit_advance(state, group_id, unit, output)
        end
    end
  end

  # Finds a work unit by its container_id across all parallel groups.
  defp find_work_unit_by_container(%ExecutionGraph{parallel_groups: groups}, container_id) do
    groups
    |> Enum.find_value(fn {group_id, group} ->
      case ParallelGroup.find_unit_by_container(group, container_id) do
        nil -> nil
        unit -> {group_id, unit}
      end
    end)
  end

  # Reads output file for a work unit.
  defp read_work_unit_output(project_path, unit_id) do
    path = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs", "worker-#{unit_id}.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> data
          {:error, _} -> %{}
        end
      {:error, _} -> %{}
    end
  end

  # Handles a unit exiting the parallel group (at exit node).
  defp handle_unit_exit(state, group_id, unit, _output) do
    group = Map.get(state.graph.parallel_groups, group_id)

    # Mark unit as completed
    new_group = ParallelGroup.complete_unit(group, unit.id)
    new_parallel_groups = Map.put(state.graph.parallel_groups, group_id, new_group)
    new_graph = %{state.graph | parallel_groups: new_parallel_groups}

    :ok = GraphPersistence.save(state.project_path, new_graph)

    # Broadcast event
    broadcast_state_change(state, Events.work_unit_finished(
      state.run_id, group_id, unit.id, :completed
    ))

    new_state = %{state | graph: new_graph}

    # Schedule more work if capacity available
    new_state = schedule_work_units(new_state, group_id)

    # Check if group is complete
    {:noreply, check_group_completion_internal(new_state, group_id)}
  end

  # Handles a unit advancing to the next node in the parallel group.
  defp handle_unit_advance(state, group_id, unit, _output) do
    group = Map.get(state.graph.parallel_groups, group_id)

    # Find next node for this unit
    next_node = find_next_node_in_group(state.graph, unit.current_node, group_id)

    if next_node == nil do
      # No next node - treat as exit
      Logger.warning("No next node found for #{unit.current_node}, treating as exit")
      handle_unit_exit(state, group_id, unit, %{})
    else
      # Advance unit to next node
      new_group = ParallelGroup.advance_unit(group, unit.id, next_node)
      new_parallel_groups = Map.put(state.graph.parallel_groups, group_id, new_group)
      new_graph = %{state.graph | parallel_groups: new_parallel_groups}

      :ok = GraphPersistence.save(state.project_path, new_graph)

      # Broadcast event
      broadcast_state_change(state, Events.work_unit_advanced(
        state.run_id, group_id, unit.id, unit.current_node, next_node
      ))

      new_state = %{state | graph: new_graph}

      # Schedule more work (including this newly pending unit)
      {:noreply, schedule_work_units(new_state, group_id)}
    end
  end

  # Finds the next node in a parallel group by following edges.
  defp find_next_node_in_group(%ExecutionGraph{nodes: nodes, edges: edges}, current_node_type, group_id) do
    # Find the exec node for current_node_type
    current_exec = nodes
    |> Map.values()
    |> Enum.find(&(&1.node_type == current_node_type && &1.parallel_group == group_id))

    if current_exec == nil do
      nil
    else
      # Find edge from this node
      case Enum.find(edges, &(&1.from == current_exec.id)) do
        nil -> nil
        edge ->
          case Map.get(nodes, edge.to) do
            nil -> nil
            target ->
              if target.parallel_group == group_id do
                target.node_type
              else
                nil  # Left the group
              end
          end
      end
    end
  end

  # Checks if a parallel group is complete and advances the pipeline.
  defp check_group_completion_internal(state, group_id) do
    group = Map.get(state.graph.parallel_groups, group_id)

    case ParallelGroup.status(group) do
      status when status in [:completed, :partial_failure, :failed] ->
        # Group is done
        Logger.info("Parallel group #{group_id} finished with status: #{status}")

        # Broadcast group completion
        stats = ParallelGroup.stats(group)
        broadcast_state_change(state, Events.parallel_group_finished(state.run_id, group_id, stats))

        # Transition back to normal pipeline execution
        new_state = %{state | status: :running}
        send(self(), :start_next_runnable)
        new_state

      _ ->
        # Group still running
        state
    end
  end

  defp handle_work_unit_failure(state, group_id, unit, error) do
    group = Map.get(state.graph.parallel_groups, group_id)

    # Mark unit as failed
    new_group = ParallelGroup.fail_unit(group, unit.id, error)
    new_parallel_groups = Map.put(state.graph.parallel_groups, group_id, new_group)
    new_graph = %{state.graph | parallel_groups: new_parallel_groups}

    :ok = GraphPersistence.save(state.project_path, new_graph)

    # Broadcast event
    broadcast_state_change(state, Events.work_unit_finished(
      state.run_id, group_id, unit.id, :failed
    ))

    new_state = %{state | graph: new_graph}

    # Schedule more work if capacity available
    new_state = schedule_work_units(new_state, group_id)

    # Check if group is complete
    {:noreply, check_group_completion_internal(new_state, group_id)}
  end

  # Test helpers - expose private functions for testing
  # Only available in test environment
  #
  # IMPORTANT: These helpers must call real code, not reimplement behavior.
  # Fake implementations that "do the right thing" mask bugs in real code.
  if Mix.env() == :test do
    def test_handle_task_result(state, _ref, result) do
      handle_rebuild_result(state, result)
    end

    # NOTE: test_handle_restart_node was removed - it had its own fake implementation
    # that didn't match real handle_info({:restart_node, _}, _) behavior.

    # NOTE: test_handle_success_with_output was removed - it reimplemented the expected
    # behavior rather than calling real code, which masked a bug in handle_graph_node_completion.

    @doc """
    Test helper: Calls real graph-based node completion handler.
    """
    def test_handle_graph_node_completion(state, container_id) do
      handle_graph_node_completion(state, container_id)
    end

    @doc """
    Test helper: Calls real graph-based node failure handler.
    """
    def test_handle_graph_node_failure(state, exec_node_id, error_subtype) do
      handle_graph_node_failure(state, exec_node_id, error_subtype)
    end

    @doc """
    Test helper: Calls real broadcast function.
    """
    def test_broadcast_state_change(state, event) do
      broadcast_state_change(state, event)
    end

    @doc """
    Test helper: Calls schedule_work_units for parallel group scheduling.
    """
    def test_schedule_work_units(state, group_id) do
      schedule_work_units(state, group_id)
    end

    @doc """
    Test helper: Calls handle_work_unit_completion.
    """
    def test_handle_work_unit_completion(state, container_id) do
      handle_work_unit_completion(state, container_id)
    end

    @doc """
    Test helper: Calls check_group_completion_internal.
    """
    def test_check_group_completion(state, group_id) do
      new_state = check_group_completion_internal(state, group_id)
      {:noreply, new_state}
    end
  end
end
