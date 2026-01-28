defmodule Orchestrator.ExecutionGraph do
  @moduledoc """
  Dynamic execution graph that grows during pipeline runs.

  Separates template (starting shape from dag.json) from execution
  (what actually happens). Each node execution creates an ExecutionNode
  with a UUID. Failures can trigger graph expansion with recovery nodes.
  """

  alias Orchestrator.DAG
  alias Orchestrator.ParallelGroup

  defmodule Node do
    @moduledoc """
    A concrete execution node in the graph.
    """
    defstruct [
      :id,           # UUID: "exec-a1b2c3d4"
      :node_type,    # "write-plan", "create-beads", "image-builder"
      :agent_config, # which agent config to use
      :status,       # :pending | :running | :completed | :failed
      :container_id, # "agent-xyz" when spawned
      :started_at,
      :completed_at,
      :output,       # captured output map
      :error,        # error info if failed
      produces_work: false,   # whether this node produces work items for parallel groups
      parallel_group: nil     # which parallel group this node belongs to
    ]

    @type t :: %__MODULE__{
            id: String.t(),
            node_type: String.t(),
            agent_config: String.t() | nil,
            status: :pending | :running | :completed | :failed,
            container_id: String.t() | nil,
            started_at: DateTime.t() | nil,
            completed_at: DateTime.t() | nil,
            output: map() | nil,
            error: term() | nil,
            produces_work: boolean(),
            parallel_group: String.t() | nil
          }
  end

  defmodule Edge do
    @moduledoc """
    An edge connecting two execution nodes.
    """
    defstruct [
      :from,       # UUID of source node
      :to,         # UUID of target node
      fan_out: false
    ]

    @type t :: %__MODULE__{
            from: String.t(),
            to: String.t() | nil,
            fan_out: boolean()
          }
  end

  defstruct [
    :id,
    :template_source,
    :commit_sha,      # HEAD SHA at pipeline start
    :started_at,      # when pipeline was created
    nodes: %{},       # %{uuid => Node}
    edges: [],        # [Edge]
    root_node: nil,   # UUID of first node
    parallel_groups: %{}  # %{group_id => ParallelGroup}
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          template_source: String.t() | nil,
          commit_sha: String.t() | nil,
          started_at: DateTime.t() | nil,
          nodes: %{String.t() => Node.t()},
          edges: [Edge.t()],
          root_node: String.t() | nil,
          parallel_groups: %{String.t() => ParallelGroup.t()}
        }

  @doc """
  Creates a new empty execution graph.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{
      id: generate_id(),
      template_source: Keyword.get(opts, :template_source),
      commit_sha: Keyword.get(opts, :commit_sha),
      started_at: DateTime.utc_now(),
      nodes: %{},
      edges: [],
      root_node: nil,
      parallel_groups: %{}
    }
  end

  defp generate_id do
    "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"
  end

  @doc """
  Creates an execution graph from a DAG template.

  Each template node becomes an ExecutionNode with a UUID.
  Edges are mapped from template node IDs to execution node UUIDs.
  """
  @spec from_template(DAG.t(), keyword()) :: t()
  def from_template(%DAG{nodes: dag_nodes, edges: dag_edges, parallel_groups: dag_parallel_groups}, opts \\ []) do
    # Create mapping from template node ID to execution node UUID
    id_mapping =
      dag_nodes
      |> Enum.map(fn dag_node ->
        {dag_node.id, generate_node_id()}
      end)
      |> Map.new()

    # Create execution nodes
    nodes =
      dag_nodes
      |> Enum.map(fn dag_node ->
        exec_id = Map.fetch!(id_mapping, dag_node.id)

        node = %Node{
          id: exec_id,
          node_type: dag_node.id,
          agent_config: dag_node.agent_config,
          status: :pending,
          produces_work: dag_node.produces_work || false,
          parallel_group: dag_node.parallel_group
        }

        {exec_id, node}
      end)
      |> Map.new()

    # Map edges to use execution node UUIDs
    # Note: DAG.Edge has a fan_in field that we don't preserve here.
    # Fan-in behavior is not yet implemented in execution graphs.
    edges =
      dag_edges
      |> Enum.map(fn dag_edge ->
        %Edge{
          from: Map.fetch!(id_mapping, dag_edge.from),
          to: if(dag_edge.to, do: Map.fetch!(id_mapping, dag_edge.to), else: nil),
          fan_out: dag_edge.fan_out || false
        }
      end)

    # Find root node (no incoming edges)
    all_tos = edges |> Enum.map(& &1.to) |> Enum.reject(&is_nil/1) |> MapSet.new()
    root_node = Enum.find_value(nodes, fn {id, _node} -> if id not in all_tos, do: id end)

    # Create empty ParallelGroup structs from DAG parallel_groups config
    parallel_groups =
      (dag_parallel_groups || %{})
      |> Enum.map(fn {group_id, config} ->
        {group_id, ParallelGroup.new(group_id, config.entry_node, config.exit_node, config.max_concurrency)}
      end)
      |> Map.new()

    %__MODULE__{
      id: generate_id(),
      template_source: Keyword.get(opts, :template_source),
      commit_sha: Keyword.get(opts, :commit_sha),
      started_at: DateTime.utc_now(),
      nodes: nodes,
      edges: edges,
      root_node: root_node,
      parallel_groups: parallel_groups
    }
  end

  defp generate_node_id do
    "exec-#{:crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)}"
  end

  @doc """
  Gets a node by its UUID.
  """
  @spec get_node(t(), String.t()) :: Node.t() | nil
  def get_node(%__MODULE__{nodes: nodes}, node_id) do
    Map.get(nodes, node_id)
  end

  @doc """
  Adds or updates a node in the graph.
  """
  @spec put_node(t(), Node.t()) :: t()
  def put_node(%__MODULE__{nodes: nodes} = graph, %Node{id: id} = node) do
    %{graph | nodes: Map.put(nodes, id, node)}
  end

  @doc """
  Marks a node as running with the given container_id.
  """
  @spec mark_running(t(), String.t(), String.t()) :: t()
  def mark_running(graph, node_id, container_id) do
    node = get_node(graph, node_id)

    updated_node = %{node |
      status: :running,
      container_id: container_id,
      started_at: DateTime.utc_now()
    }

    put_node(graph, updated_node)
  end

  @doc """
  Marks a node as completed with the given output.
  """
  @spec mark_completed(t(), String.t(), map()) :: t()
  def mark_completed(graph, node_id, output) do
    node = get_node(graph, node_id)

    updated_node = %{node |
      status: :completed,
      output: output,
      completed_at: DateTime.utc_now()
    }

    put_node(graph, updated_node)
  end

  @doc """
  Marks a node as failed with the given error.
  """
  @spec mark_failed(t(), String.t(), term()) :: t()
  def mark_failed(graph, node_id, error) do
    node = get_node(graph, node_id)

    updated_node = %{node |
      status: :failed,
      error: error,
      completed_at: DateTime.utc_now()
    }

    put_node(graph, updated_node)
  end

  @doc """
  Returns list of nodes that are ready to run.

  A node is runnable if:
  - Its status is :pending
  - All predecessor nodes are :completed
  """
  @spec next_runnable(t()) :: [Node.t()]
  def next_runnable(%__MODULE__{nodes: nodes, edges: edges} = _graph) do
    # Build map of node_id -> list of predecessor node_ids
    predecessors =
      edges
      |> Enum.reject(&is_nil(&1.to))
      |> Enum.group_by(& &1.to, & &1.from)

    # Find pending nodes whose predecessors are all completed
    nodes
    |> Map.values()
    |> Enum.filter(fn node ->
      node.status == :pending and all_predecessors_completed?(node.id, predecessors, nodes)
    end)
  end

  defp all_predecessors_completed?(node_id, predecessors, nodes) do
    preds = Map.get(predecessors, node_id, [])

    Enum.all?(preds, fn pred_id ->
      case Map.get(nodes, pred_id) do
        # Completed is the normal success case
        %Node{status: :completed} -> true
        # Failed nodes also "complete" for recovery paths (image-builder follows failed)
        %Node{status: :failed} -> true
        _ -> false
      end
    end)
  end

  @doc """
  Returns the overall status of the execution graph.

  Status precedence:
  - :running if any node is running
  - :completed if all nodes completed successfully
  - :rebuilding if there are both failed AND pending nodes (recovery in progress)
  - :pending if there are pending nodes (no failures)
  - :failed only if there are failed nodes AND no pending nodes
  """
  @spec status(t()) :: :pending | :running | :completed | :failed | :rebuilding
  def status(%__MODULE__{nodes: nodes}) do
    statuses = nodes |> Map.values() |> Enum.map(& &1.status)

    has_failed = :failed in statuses
    has_pending = :pending in statuses

    cond do
      :running in statuses -> :running
      Enum.all?(statuses, &(&1 == :completed)) -> :completed
      # Failed + pending = recovery in progress (rebuilding image)
      has_failed and has_pending -> :rebuilding
      # Just pending = normal progression
      has_pending -> :pending
      has_failed -> :failed
      true -> :pending
    end
  end

  @doc """
  Activates a parallel group with work items from a producer node.

  Takes a graph, group_id, and a list of items from the producer's output.
  Each item should have an `id` and `data` field.
  """
  @spec activate_parallel_group(t(), String.t(), [%{id: String.t(), data: map()}]) :: t()
  def activate_parallel_group(%__MODULE__{parallel_groups: groups} = graph, group_id, items) do
    case Map.get(groups, group_id) do
      nil ->
        graph

      group ->
        updated_group = ParallelGroup.add_units(group, items)
        %{graph | parallel_groups: Map.put(groups, group_id, updated_group)}
    end
  end

  @doc """
  Adds a recovery path after a failed node.

  For :missing_tool recovery:
  1. Creates an image-builder node
  2. Creates a retry node (same type as failed)
  3. Wires: failed -> image-builder -> retry -> (original successors)

  Returns the graph unchanged if the failed node is already an image-builder
  (to prevent infinite recovery loops).
  """
  @spec add_recovery_path(t(), String.t(), atom()) :: t()
  def add_recovery_path(graph, failed_node_id, :missing_tool) do
    failed_node = get_node(graph, failed_node_id)

    # Don't add recovery path if the failed node is already an image-builder
    # This prevents infinite loops: image-builder -> image-builder -> ...
    if failed_node.node_type == "image-builder" do
      graph
    else
      add_recovery_path_impl(graph, failed_node_id, failed_node)
    end
  end

  defp add_recovery_path_impl(graph, failed_node_id, failed_node) do
    # Create image-builder node
    image_builder = %Node{
      id: generate_node_id(),
      node_type: "image-builder",
      agent_config: "image-builder",
      status: :pending
    }

    # Create retry node (same type as failed, inheriting parallel_group and produces_work)
    retry_node = %Node{
      id: generate_node_id(),
      node_type: failed_node.node_type,
      agent_config: failed_node.agent_config,
      parallel_group: failed_node.parallel_group,
      produces_work: failed_node.produces_work,
      status: :pending
    }

    # Find edges FROM the failed node (to reconnect to retry)
    {outgoing_edges, other_edges} =
      Enum.split_with(graph.edges, fn e -> e.from == failed_node_id end)

    # Create new edges:
    # 1. failed -> image-builder
    # 2. image-builder -> retry
    # 3. retry -> (original successors, with original properties like fan_out)
    new_edges = [
      %Edge{from: failed_node_id, to: image_builder.id, fan_out: false},
      %Edge{from: image_builder.id, to: retry_node.id, fan_out: false}
    ]

    # Reconnect outgoing edges from retry instead of failed
    reconnected_edges =
      Enum.map(outgoing_edges, fn edge ->
        %{edge | from: retry_node.id}
      end)

    %{graph |
      nodes: graph.nodes
        |> Map.put(image_builder.id, image_builder)
        |> Map.put(retry_node.id, retry_node),
      edges: other_edges ++ new_edges ++ reconnected_edges
    }
  end
end
