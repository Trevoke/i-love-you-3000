defmodule Orchestrator.PipelineExecutor do
  @moduledoc """
  Executes a DAG pipeline from a design document.

  Spawns agents for each node, handles checkpoints, coordinates fan-out/fan-in.
  """

  use GenServer
  require Logger

  alias Orchestrator.{AgentConfig, PipelineRuns, SandboxSupervisor}

  defstruct [
    :project_path,
    :design_doc,
    :run_id,
    :dag,
    :current_node,
    :current_agent_id,
    :supervisor,
    :pubsub,
    :max_workers,
    status: :running,
    completed_nodes: [],
    node_outputs: %{}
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

    # Create pipeline run record
    {:ok, run} = PipelineRuns.create(project_path, design_doc, max_workers: max_workers)

    # Find first node
    first_node = find_first_node(dag)

    state = %__MODULE__{
      project_path: project_path,
      design_doc: design_doc,
      run_id: run.id,
      dag: dag,
      current_node: first_node && first_node.id,
      supervisor: supervisor,
      pubsub: pubsub,
      max_workers: max_workers
    }

    # Update run with current node
    PipelineRuns.update(project_path, run.id, %{current_node: state.current_node})

    # Subscribe to sandbox events if pubsub configured
    if pubsub do
      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub, "sandbox:#{project_id}")
    end

    # Start first node (async to not block init)
    if first_node do
      send(self(), :start_current_node)
    end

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
      node_outputs: state.node_outputs
    }
    {:reply, public_state, state}
  end

  @impl true
  def handle_cast(:approve_checkpoint, %{status: :paused} = state) do
    # Resume by starting next node
    send(self(), :advance_to_next_node)
    {:noreply, %{state | status: :running}}
  end

  def handle_cast(:approve_checkpoint, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast(:abort, state) do
    # Stop current agent if running
    if state.current_agent_id do
      SandboxSupervisor.stop_container(state.supervisor, state.current_agent_id)
    end

    PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
    broadcast_state_change(state, :aborted)

    {:stop, :normal, %{state | status: :failed}}
  end

  @impl true
  def handle_info(:start_current_node, state) do
    case start_node(state, state.current_node) do
      {:ok, agent_id} ->
        {:noreply, %{state | current_agent_id: agent_id}}

      {:error, reason} ->
        Logger.error("Failed to start node #{state.current_node}: #{inspect(reason)}")
        PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
        broadcast_state_change(state, {:node_failed, state.current_node, reason})
        {:noreply, %{state | status: :failed}}
    end
  end

  @impl true
  def handle_info(:advance_to_next_node, state) do
    next_node = find_next_node(state.dag, state.current_node)

    if next_node do
      completed = [state.current_node | state.completed_nodes]
      state = %{state | current_node: next_node.id, completed_nodes: completed}

      PipelineRuns.update(state.project_path, state.run_id, %{
        current_node: next_node.id,
        completed_nodes: completed
      })

      send(self(), :start_current_node)
      {:noreply, state}
    else
      # Pipeline complete
      completed = [state.current_node | state.completed_nodes]
      PipelineRuns.update(state.project_path, state.run_id, %{
        status: :completed,
        current_node: nil,
        completed_nodes: completed
      })

      broadcast_state_change(state, :completed)
      {:noreply, %{state | status: :completed, current_node: nil, completed_nodes: completed}}
    end
  end

  @impl true
  def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}}, state)
      when agent_id == state.current_agent_id do
    # Agent completed successfully - capture output
    node_outputs = capture_node_output(state)
    state = %{state | node_outputs: node_outputs}

    node = find_node(state.dag, state.current_node)
    edge = find_edge_from(state.dag, state.current_node)

    cond do
      # Check if this is a fan-out point
      edge && edge.fan_out ->
        handle_fan_out(state)

      # Check if checkpoint required
      requires_checkpoint?(state, node) ->
        PipelineRuns.update(state.project_path, state.run_id, %{status: :paused})
        broadcast_state_change(state, :awaiting_approval)
        {:noreply, %{state | status: :paused}}

      # Auto-advance
      true ->
        send(self(), :advance_to_next_node)
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}}, state)
      when agent_id == state.current_agent_id and subtype in ["error_max_turns", "error_during_execution"] do
    # Agent failed - check for failure prompt
    handle_agent_failure(state, subtype)
  end

  @impl true
  def handle_info({:sandbox_output, _agent_id, _output}, state) do
    # Ignore other sandbox output
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private functions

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

  defp requires_checkpoint?(state, node) do
    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, config} -> config.requires_approval
      _ -> false
    end
  end

  defp handle_fan_out(state) do
    # TODO: Delegate to BeadsCoordinator, watch for fan-in
    Logger.info("Fan-out at #{state.current_node} - delegating to BeadsCoordinator")
    {:noreply, state}
  end

  defp handle_agent_failure(state, error_subtype) do
    node = find_node(state.dag, state.current_node)

    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, %{on_failure_prompt: prompt}} when is_binary(prompt) ->
        # Spawn agent with failure prompt
        Logger.info("Agent failed, spawning with failure prompt")
        # TODO: Implement failure handling agent spawn
        {:noreply, %{state | status: :failed}}

      _ ->
        # No failure prompt, pause for user
        PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
        broadcast_state_change(state, {:node_failed, state.current_node, error_subtype})
        {:noreply, %{state | status: :failed}}
    end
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

  defp broadcast_state_change(%{pubsub: nil}, _event), do: :ok

  defp broadcast_state_change(state, event) do
    project_id = Path.basename(state.project_path)
    Phoenix.PubSub.broadcast(state.pubsub, "pipeline:#{project_id}", {:pipeline_event, state.run_id, event})
  end
end
