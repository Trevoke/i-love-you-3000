defmodule Orchestrator.PipelineExecutor do
  @moduledoc """
  Executes a DAG pipeline from a design document.

  Spawns agents for each node, handles checkpoints, coordinates fan-out/fan-in.
  """

  use GenServer
  require Logger

  alias Orchestrator.{AgentConfig, ExecutionGraph, ProjectImageBuilder, SandboxSupervisor}
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  defstruct [
    :project_path,
    :design_doc,
    :run_id,
    :graph,              # ExecutionGraph (replaces :dag, :current_node, :completed_nodes)
    :current_node,       # KEEP for now - will be removed in later task
    :current_agent_id,   # KEEP for now
    :dag,                # KEEP for now - will be removed in later task
    :supervisor,
    :pubsub,
    :max_workers,
    :rebuild_task,
    :failed_node,
    status: :running,
    completed_nodes: [],  # KEEP for now
    active_nodes: %{},    # %{exec_node_id => container_id} for parallel execution
    node_outputs: %{},
    worker_outputs: %{},
    active_workers: %{},
    pending_beads: []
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
  @spec check_for_missing_tool_on_failure(map()) :: {:missing_tool, String.t(), String.t()} | nil
  def check_for_missing_tool_on_failure(%{project_path: project_path, current_node: node_id}) do
    case read_node_output(project_path, node_id) do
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
  """
  @spec start_image_rebuild(%__MODULE__{}, String.t(), String.t()) :: {:noreply, %__MODULE__{}}
  def start_image_rebuild(state, tool, context) do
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
        failed_node: state.current_node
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

    # Load DAG
    dag = Orchestrator.DAG.load(project_path)

    # Create ExecutionGraph from DAG template
    graph = ExecutionGraph.from_template(dag, template_source: design_doc)

    # Ensure runs directory exists and persist initial graph state
    runs_dir = Path.join([project_path, ".i-love-you-3000", "runs"])
    File.mkdir_p!(runs_dir)
    :ok = GraphPersistence.save(project_path, graph)

    # Ensure pipeline outputs directory exists
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs"])
    File.mkdir_p!(outputs_dir)

    # Find first node
    first_node = find_first_node(dag)

    state = %__MODULE__{
      project_path: project_path,
      design_doc: design_doc,
      run_id: graph.id,
      graph: graph,
      dag: dag,
      current_node: first_node && first_node.id,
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
    public_state = %{
      run_id: state.run_id,
      design_doc: state.design_doc,
      current_node: state.current_node,
      completed_nodes: state.completed_nodes,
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

    # Also stop legacy current_agent_id if set (backward compat during migration)
    # Only stop if current_agent_id is NOT already tracked in active_nodes values
    # (active_nodes maps exec_node_id => container_id, so we check values not keys)
    already_stopped = Enum.any?(state.active_nodes, fn {_node_id, container_id} ->
      container_id == state.current_agent_id
    end)

    if state.current_agent_id && !already_stopped do
      SandboxSupervisor.stop_container(state.supervisor, state.current_agent_id)
    end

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
  def handle_info(:start_current_node, state) do
    case start_node(state, state.current_node) do
      {:ok, agent_id} ->
        {:noreply, %{state | current_agent_id: agent_id}}

      {:error, reason} ->
        Logger.error("Failed to start node #{state.current_node}: #{inspect(reason)}")
        new_graph = maybe_mark_failed(state.graph, state.current_node, reason)
        if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)
        broadcast_state_change(state, {:node_failed, state.current_node, reason})
        {:noreply, %{state | graph: new_graph || state.graph, status: :failed}}
    end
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

            # Update legacy fields for backward compatibility
            new_state = %{state |
              graph: new_graph,
              active_nodes: active_nodes,
              current_node: node.node_type,
              current_agent_id: container_id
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

  @impl true
  def handle_info(:advance_to_next_node, state) do
    next_node = find_next_node(state.dag, state.current_node)

    if next_node do
      completed = [state.current_node | state.completed_nodes]
      state = %{state | current_node: next_node.id, completed_nodes: completed}

      send(self(), :start_current_node)
      {:noreply, state}
    else
      # Pipeline complete
      completed = [state.current_node | state.completed_nodes]

      :ok = GraphPersistence.save(state.project_path, state.graph)
      broadcast_state_change(state, :completed)
      {:noreply, %{state | status: :completed, current_node: nil, completed_nodes: completed}}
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
  # This handler is placed BEFORE the legacy current_agent_id handler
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

  # Legacy handler - kept for backward compatibility
  # Will be removed once graph-based execution is fully migrated
  @impl true
  def handle_info(
        {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
        state
      )
      when agent_id == state.current_agent_id do
    # Agent completed successfully - capture output
    node_outputs = capture_node_output(state)
    state = %{state | node_outputs: node_outputs}

    # Check if the output indicates a missing tool (agent followed Missing Tool Protocol)
    current_output = Map.get(node_outputs, state.current_node, %{})

    case detect_missing_tool(current_output) do
      {:missing_tool, tool, context} = missing_info ->
        # Agent reported missing tool - trigger rebuild
        Logger.warning("Agent reported missing tool in output: #{tool}")
        handle_missing_tool(state, missing_info)
        start_image_rebuild(state, tool, context)

      nil ->
        # Continue with fan-out/checkpoint/advance logic
        node = find_node(state.dag, state.current_node)
        edge = find_edge_from(state.dag, state.current_node)

        cond do
          # Check if this is a fan-out point
          edge && edge.fan_out ->
            handle_fan_out(state)

          # Check if checkpoint required
          requires_checkpoint?(state, node) ->
            broadcast_state_change(state, :awaiting_approval)
            {:noreply, %{state | status: :paused}}

          # Auto-advance
          true ->
            send(self(), :advance_to_next_node)
            {:noreply, state}
        end
    end
  end

  # Graph-based failure handler - matches when container is in active_nodes
  # This handler is placed BEFORE the legacy current_agent_id handler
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
        # Not in active_nodes - fall through to legacy handler behavior
        if agent_id == state.current_agent_id do
          handle_agent_failure(state, subtype)
        else
          {:noreply, state}
        end
    end
  end

  # Legacy handler - kept for backward compatibility
  # Will be removed once graph-based execution is fully migrated
  @impl true
  def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}}, state)
      when agent_id == state.current_agent_id and
             subtype in ["error_max_turns", "error_during_execution"] do
    # Agent failed - check for failure prompt
    handle_agent_failure(state, subtype)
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
        # Not in active_nodes - check legacy current_agent_id
        if container_id == state.current_agent_id do
          handle_agent_stopped_legacy(state)
        else
          {:noreply, state}
        end
    end
  end

  # Legacy handler for agent_stopped when not using graph-based execution
  @impl true
  def handle_info({:agent_stopped, container_id}, state)
      when container_id == state.current_agent_id do
    handle_agent_stopped_legacy(state)
  end

  @impl true
  def handle_info({:agent_stopped, _container_id}, state) do
    # Ignore stopped events for agents we're not tracking
    {:noreply, state}
  end

  defp handle_agent_stopped_legacy(state) do
    Logger.info("Agent stopped (legacy mode), checking output file for #{state.current_node}")

    case check_for_missing_tool_on_failure(state) do
      {:missing_tool, tool, context} = missing_info ->
        Logger.warning("Agent failed due to missing tool: #{tool}")
        handle_missing_tool(state, missing_info)
        start_image_rebuild(state, tool, context)

      nil ->
        # Check if output indicates success
        case read_node_output(state.project_path, state.current_node) do
          {:ok, %{"status" => "success"} = output} ->
            # Treat as success - capture output and advance
            node_outputs = Map.put(state.node_outputs, state.current_node, output)
            new_state = %{state | node_outputs: node_outputs}
            send(self(), :advance_to_next_node)
            {:noreply, new_state}

          _ ->
            # Unknown failure
            Logger.warning("Agent stopped unexpectedly without result or missing_tool")
            broadcast_state_change(state, :node_failed)
            {:noreply, %{state | status: :failed}}
        end
    end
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
  def handle_info({:restart_node, node_id}, %{status: :running} = state) do
    Logger.info("Restarting node after rebuild: #{node_id}")

    case start_node(%{state | current_node: node_id}, node_id) do
      {:ok, agent_id} ->
        {:noreply, %{state | current_node: node_id, current_agent_id: agent_id}}

      {:error, reason} ->
        Logger.error("Failed to restart node #{node_id}: #{inspect(reason)}")
        new_graph = maybe_mark_failed(state.graph, node_id, reason)
        if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)
        broadcast_state_change(state, {:node_failed, node_id, reason})
        {:noreply, %{state | graph: new_graph || state.graph, status: :failed}}
    end
  end

  def handle_info({:restart_node, _node_id}, state) do
    Logger.warning("Ignoring :restart_node - pipeline status is #{state.status}, not :running")
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private functions

  # Helper to safely mark a graph node as failed, returning nil if graph is nil
  defp maybe_mark_failed(nil, _node_id, _reason), do: nil
  defp maybe_mark_failed(graph, node_id, reason), do: ExecutionGraph.mark_failed(graph, node_id, reason)

  defp find_first_node(%{nodes: nodes, edges: edges}) do
    # First node has no incoming edges
    all_tos = MapSet.new(edges, & &1.to)
    Enum.find(nodes, fn n -> n.id not in all_tos end)
  end

  defp find_node(%{nodes: nodes}, node_id) do
    Enum.find(nodes, &(&1.id == node_id))
  end

  defp find_edge_from(%{edges: edges}, node_id) do
    Enum.find(edges, &(&1.from == node_id))
  end

  defp find_next_node(dag, current_id) do
    edge = find_edge_from(dag, current_id)
    if edge && edge.to, do: find_node(dag, edge.to), else: nil
  end

  defp start_node(state, node_id) do
    node = find_node(state.dag, node_id)
    context = build_context_prompt(state)

    case SandboxSupervisor.spawn_worker(
           state.supervisor,
           project_id: Path.basename(state.project_path),
           codebase_path: state.project_path,
           bead_id: "pipeline-#{state.run_id}-#{node_id}",
           bead_title: node.name,
           agent_config: node.agent_config,
           context_prompt: context,
           env: []
         ) do
      {:ok, container} ->
        broadcast_state_change(state, {:node_started, node_id})
        {:ok, container.id}

      {:error, reason} ->
        {:error, reason}
    end
  end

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

  defp requires_checkpoint?(state, node) do
    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, config} -> config.requires_approval
      _ -> false
    end
  end

  defp handle_fan_out(state) do
    case Map.get(state.node_outputs, state.current_node) do
      %{"beads" => beads} when is_list(beads) and length(beads) > 0 ->
        # Start fan-out with bead list
        Logger.info("Fan-out: #{length(beads)} beads to process")

        # Take up to max_workers beads to start
        {to_start, pending} = Enum.split(beads, state.max_workers)

        # Spawn workers for initial batch
        active_workers = spawn_bead_workers(state, to_start)

        new_state = %{
          state
          | active_workers: active_workers,
            pending_beads: pending,
            status: :fan_out
        }

        {:noreply, new_state}

      _ ->
        Logger.warning("Fan-out node has no beads output, advancing")
        advance_to_next(state)
        {:noreply, state}
    end
  end

  # Helper to advance using graph-based or legacy mode
  defp advance_to_next(%{graph: graph} = _state) when graph != nil do
    send(self(), :start_next_runnable)
  end

  defp advance_to_next(_state) do
    send(self(), :advance_to_next_node)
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
    completed = [bead_id | state.completed_nodes]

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
        completed_nodes: completed,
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

  defp handle_agent_failure(state, error_subtype) do
    # First, check if this is a missing tool situation
    case check_for_missing_tool_on_failure(state) do
      {:missing_tool, tool, context} = missing_info ->
        Logger.warning("Agent failed due to missing tool: #{tool}")
        # Update requirements.txt for next build
        handle_missing_tool(state, missing_info)
        # Start async image rebuild
        start_image_rebuild(state, tool, context)

      nil ->
        # Not a missing tool - use regular failure handling
        handle_regular_failure(state, error_subtype)
    end
  end

  defp handle_regular_failure(state, error_subtype) do
    node = find_node(state.dag, state.current_node)

    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, %{on_failure_prompt: prompt}} when is_binary(prompt) ->
        # Spawn agent with failure prompt
        Logger.info("Agent failed, spawning with failure prompt")
        # TODO: Implement failure handling agent spawn
        new_graph = maybe_mark_failed(state.graph, state.current_node, {:error, error_subtype})
        if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)
        {:noreply, %{state | graph: new_graph || state.graph, status: :failed}}

      _ ->
        # No failure prompt, mark as failed
        new_graph = maybe_mark_failed(state.graph, state.current_node, {:error, error_subtype})
        if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)
        broadcast_state_change(state, {:node_failed, state.current_node, error_subtype})
        {:noreply, %{state | graph: new_graph || state.graph, status: :failed}}
    end
  end

  defp handle_rebuild_result(state, :ok) do
    Logger.info("Image rebuild successful, restarting node: #{state.failed_node}")

    # Broadcast state change
    broadcast_state_change(state, :rebuild_complete)

    # Decide how to restart based on whether we're using graph-based recovery
    # Graph-based: failed_node is exec_node_id (starts with "exec-")
    # Legacy: failed_node is node_type (e.g., "step-1", "worker")
    new_graph =
      if is_binary(state.failed_node) and String.starts_with?(state.failed_node, "exec-") do
        # Graph-based recovery: The image was built by ProjectImageBuilder.build_with_retry,
        # NOT by running the image-builder node through the graph. We need to mark the
        # image-builder node as completed so next_runnable returns the retry node.
        mark_image_builder_completed(state.graph, state.failed_node)
      else
        state.graph
      end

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

    # Trigger next runnable (will be retry node for graph-based, or specific node for legacy)
    if is_binary(state.failed_node) and String.starts_with?(state.failed_node, "exec-") do
      send(self(), :start_next_runnable)
    else
      send(self(), {:restart_node, state.failed_node})
    end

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

  defp capture_node_output(state) do
    case read_node_output(state.project_path, state.current_node) do
      {:ok, output} ->
        Map.put(state.node_outputs, state.current_node, output)

      {:error, _} ->
        # Node didn't write output - that's okay for some nodes
        state.node_outputs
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

            # Update node_outputs for backward compatibility
            new_node_outputs = Map.put(state.node_outputs, node.node_type, output)

            # Update current_node for fan-out compatibility
            new_state = %{state |
              graph: new_graph,
              active_nodes: new_active_nodes,
              node_outputs: new_node_outputs,
              current_node: node.node_type
            }

            # Check if this node has a fan-out edge
            edge = Enum.find(new_graph.edges, &(&1.from == exec_node_id))

            if edge && edge.fan_out do
              # Fan-out: spawn parallel workers for beads
              handle_fan_out(new_state)
            else
              # Normal: trigger next runnable node
              send(self(), :start_next_runnable)
              {:noreply, new_state}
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
        # Note: Use exec_node_id instead of state.current_node for failed_node tracking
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

  defp broadcast_state_change(%{pubsub: nil}, _event), do: :ok

  defp broadcast_state_change(state, event) do
    project_id = Path.basename(state.project_path)

    Phoenix.PubSub.broadcast(
      state.pubsub,
      "pipeline:#{project_id}",
      {:pipeline_event, state.run_id, event}
    )
  end

  # Test helpers - expose private functions for testing
  # Only available in test environment
  #
  # IMPORTANT: These helpers must call real code, not reimplement behavior.
  # Fake implementations that "do the right thing" mask bugs in real code.
  if Mix.env() == :test do
    def test_handle_agent_failure(state, error_subtype) do
      handle_agent_failure(state, error_subtype)
    end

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
  end
end
