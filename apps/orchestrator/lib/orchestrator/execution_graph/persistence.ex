defmodule Orchestrator.ExecutionGraph.Persistence do
  @moduledoc """
  Persists execution graphs to disk.

  Storage layout:
    .i-love-you-3000/runs/<run-id>/graph.json
  """

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.{Node, Edge}
  alias Orchestrator.ParallelGroup

  @runs_dir ".i-love-you-3000/runs"

  @doc """
  Saves an execution graph to disk.
  """
  @spec save(String.t(), ExecutionGraph.t()) :: :ok
  def save(project_path, %ExecutionGraph{id: run_id} = graph) do
    run_dir = Path.join([project_path, @runs_dir, run_id])
    File.mkdir_p!(run_dir)

    graph_path = Path.join(run_dir, "graph.json")
    content = Jason.encode!(to_map(graph), pretty: true)
    File.write!(graph_path, content)
    :ok
  end

  @doc """
  Loads an execution graph from disk.
  """
  @spec load(String.t(), String.t()) :: {:ok, ExecutionGraph.t()} | {:error, :not_found | :invalid_json}
  def load(project_path, run_id) do
    graph_path = Path.join([project_path, @runs_dir, run_id, "graph.json"])

    case File.read(graph_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, from_map(data)}
          {:error, _} -> {:error, :invalid_json}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, _reason} ->
        {:error, :not_found}
    end
  end

  defp to_map(%ExecutionGraph{} = graph) do
    %{
      "id" => graph.id,
      "template_source" => graph.template_source,
      "commit_sha" => graph.commit_sha,
      "started_at" => if(graph.started_at, do: DateTime.to_iso8601(graph.started_at)),
      "root_node" => graph.root_node,
      "nodes" => graph.nodes |> Enum.map(fn {_id, node} -> node_to_map(node) end),
      "edges" => Enum.map(graph.edges, &edge_to_map/1),
      "parallel_groups" => parallel_groups_to_map(graph.parallel_groups)
    }
  end

  defp parallel_groups_to_map(groups) when is_map(groups) do
    Map.new(groups, fn {id, group} -> {id, ParallelGroup.to_map(group)} end)
  end
  defp parallel_groups_to_map(_), do: %{}

  defp node_to_map(%Node{} = node) do
    %{
      "id" => node.id,
      "node_type" => node.node_type,
      "agent_config" => node.agent_config,
      "status" => Atom.to_string(node.status),
      "container_id" => node.container_id,
      "started_at" => if(node.started_at, do: DateTime.to_iso8601(node.started_at)),
      "completed_at" => if(node.completed_at, do: DateTime.to_iso8601(node.completed_at)),
      "output" => node.output,
      "error" => if(node.error, do: inspect(node.error)),
      "produces_work" => node.produces_work,
      "parallel_group" => node.parallel_group
    }
  end

  defp edge_to_map(%Edge{} = edge) do
    %{
      "from" => edge.from,
      "to" => edge.to,
      "fan_out" => edge.fan_out
    }
  end

  defp from_map(data) do
    nodes =
      data["nodes"]
      |> Enum.map(&node_from_map/1)
      |> Map.new(fn node -> {node.id, node} end)

    edges = Enum.map(data["edges"], &edge_from_map/1)

    parallel_groups = parallel_groups_from_map(data["parallel_groups"])

    %ExecutionGraph{
      id: data["id"],
      template_source: data["template_source"],
      commit_sha: data["commit_sha"],
      started_at: parse_datetime(data["started_at"]),
      root_node: data["root_node"],
      nodes: nodes,
      edges: edges,
      parallel_groups: parallel_groups
    }
  end

  defp parallel_groups_from_map(nil), do: %{}
  defp parallel_groups_from_map(groups) when is_map(groups) do
    Map.new(groups, fn {id, group_map} -> {id, ParallelGroup.from_map(group_map)} end)
  end

  defp node_from_map(data) do
    %Node{
      id: data["id"],
      node_type: data["node_type"],
      agent_config: data["agent_config"],
      status: String.to_existing_atom(data["status"]),
      container_id: data["container_id"],
      started_at: parse_datetime(data["started_at"]),
      completed_at: parse_datetime(data["completed_at"]),
      output: data["output"],
      error: data["error"],
      produces_work: data["produces_work"] || false,
      parallel_group: data["parallel_group"]
    }
  end

  defp edge_from_map(data) do
    %Edge{
      from: data["from"],
      to: data["to"],
      fan_out: data["fan_out"] || false
    }
  end

  @doc """
  Gets the currently active (in-progress) execution graph, if any.

  A graph is considered active if it has:
  - Running nodes (actively executing), OR
  - Pending nodes (waiting to run, possibly in recovery)

  This correctly identifies graphs in rebuilding/recovery states where
  no nodes are currently running but recovery nodes are pending.
  """
  @spec get_active(String.t()) :: {:ok, ExecutionGraph.t()} | :none
  def get_active(project_path) do
    runs = list_runs(project_path)

    # Prefer graphs with running nodes, fall back to graphs with pending nodes
    case Enum.find(runs, &has_running_node?/1) do
      nil ->
        # No running graphs, check for graphs in progress (have pending nodes)
        case Enum.find(runs, &is_in_progress?/1) do
          nil -> :none
          graph -> {:ok, graph}
        end

      graph ->
        {:ok, graph}
    end
  end

  defp has_running_node?(%ExecutionGraph{nodes: nodes}) do
    Enum.any?(nodes, fn {_id, node} -> node.status == :running end)
  end

  defp is_in_progress?(%ExecutionGraph{nodes: nodes}) do
    statuses = nodes |> Map.values() |> Enum.map(& &1.status)

    # In progress if there are pending nodes AND not all nodes are pending
    # (pure pending means never started, which we might not want to show)
    has_pending = :pending in statuses
    has_non_pending = Enum.any?(statuses, &(&1 != :pending))

    has_pending and has_non_pending
  end

  @doc """
  Lists all runs for a project.
  Returns list of ExecutionGraph structs (summary only - nodes/edges loaded).
  """
  @spec list_runs(String.t()) :: [ExecutionGraph.t()]
  def list_runs(project_path) do
    runs_dir = Path.join(project_path, @runs_dir)

    case File.ls(runs_dir) do
      {:ok, dirs} ->
        dirs
        |> Enum.filter(&String.starts_with?(&1, "run-"))
        |> Enum.map(fn run_id ->
          case load(project_path, run_id) do
            {:ok, graph} -> graph
            {:error, _} -> nil
          end
        end)
        |> Enum.reject(&is_nil/1)

      {:error, _} ->
        []
    end
  end

  defp parse_datetime(nil), do: nil
  defp parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  @doc """
  Lists available design docs for pipeline runs.
  Design docs are markdown files ending in `-design.md` in the docs/plans directory.
  """
  @spec list_available_designs(String.t()) :: [String.t()]
  def list_available_designs(project_path) do
    plans_dir = Path.join(project_path, "docs/plans")

    case File.ls(plans_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, "-design.md"))
        |> Enum.map(&"docs/plans/#{&1}")

      {:error, _} ->
        []
    end
  end
end
