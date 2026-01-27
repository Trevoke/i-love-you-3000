defmodule Orchestrator.DAG do
  @moduledoc """
  Manages DAG configuration for node pipelines.
  """

  defstruct nodes: [], edges: [], parallel_groups: %{}

  defmodule Node do
    defstruct [:id, :name, :description, :agent_config, :prompt, produces_work: false, parallel_group: nil]
  end

  defmodule Edge do
    defstruct [:from, :to, fan_out: false, fan_in: false]
  end

  defmodule Item do
    defstruct [:type, :id, :node]
  end

  defmodule ParallelGroupConfig do
    @moduledoc """
    Configuration for a parallel processing group.
    """

    @type t :: %__MODULE__{
            max_concurrency: pos_integer(),
            entry_node: String.t(),
            exit_node: String.t()
          }

    @enforce_keys [:max_concurrency, :entry_node, :exit_node]
    defstruct [:max_concurrency, :entry_node, :exit_node]
  end

  @orchestrator_dir ".i-love-you-3000"
  @dag_file "dag.json"

  def load(project_path) do
    dag_path = Path.join([project_path, @orchestrator_dir, @dag_file])

    case File.read(dag_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> from_map(data)
          _ -> %__MODULE__{}
        end

      _ ->
        %__MODULE__{}
    end
  end

  def save(project_path, %__MODULE__{} = dag) do
    dir = Path.join(project_path, @orchestrator_dir)
    File.mkdir_p!(dir)

    dag_path = Path.join(dir, @dag_file)
    content = Jason.encode!(to_map(dag), pretty: true)
    File.write!(dag_path, content)
  end

  def list_items(%__MODULE__{nodes: nodes, edges: edges}) do
    # Build ordered list with fan markers inserted
    node_map = Map.new(nodes, &{&1.id, &1})
    edge_map = Map.new(edges, &{&1.from, &1})

    # Find first node (no incoming edge)
    all_tos = MapSet.new(edges, & &1.to)
    first_id = Enum.find(nodes, fn n -> n.id not in all_tos end)

    if first_id do
      build_list(first_id.id, node_map, edge_map, [])
    else
      Enum.map(nodes, fn n -> %Item{type: :node, id: n.id, node: n} end)
    end
  end

  defp build_list(nil, _node_map, _edge_map, acc), do: Enum.reverse(acc)

  defp build_list(node_id, node_map, edge_map, acc) do
    node = Map.get(node_map, node_id)
    edge = Map.get(edge_map, node_id)

    acc = [%Item{type: :node, id: node_id, node: node} | acc]

    acc =
      if edge && edge.fan_out do
        [%Item{type: :fan_out, id: "fan_out_#{node_id}", node: nil} | acc]
      else
        acc
      end

    next_id = if edge, do: edge.to, else: nil

    acc =
      if edge && edge.fan_in do
        [%Item{type: :fan_in, id: "fan_in_#{node_id}", node: nil} | acc]
      else
        acc
      end

    build_list(next_id, node_map, edge_map, acc)
  end

  @doc """
  Parses a DAG from a JSON string.
  """
  def from_json(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, data} -> from_map(data)
      _ -> %__MODULE__{}
    end
  end

  def from_map(%{"nodes" => nodes, "edges" => edges} = map) do
    %__MODULE__{
      nodes: Enum.map(nodes, &node_from_map/1),
      edges: Enum.map(edges, &edge_from_map/1),
      parallel_groups: parse_parallel_groups(Map.get(map, "parallel_groups", %{}))
    }
  end

  def from_map(_), do: %__MODULE__{}

  defp node_from_map(%{"id" => id} = map) do
    %Node{
      id: id,
      name: Map.get(map, "name", id),
      description: Map.get(map, "description", ""),
      agent_config: Map.get(map, "agent_config"),
      prompt: Map.get(map, "prompt"),
      produces_work: Map.get(map, "produces_work", false),
      parallel_group: Map.get(map, "parallel_group")
    }
  end

  defp edge_from_map(%{"from" => from} = map) do
    %Edge{
      from: from,
      to: Map.get(map, "to"),
      fan_out: Map.get(map, "fan_out", false),
      fan_in: Map.get(map, "fan_in", false)
    }
  end

  defp parse_parallel_groups(nil), do: %{}
  defp parse_parallel_groups(groups) when is_map(groups) do
    Map.new(groups, fn {id, config} ->
      {id, %ParallelGroupConfig{
        max_concurrency: Map.fetch!(config, "max_concurrency"),
        entry_node: Map.fetch!(config, "entry_node"),
        exit_node: Map.fetch!(config, "exit_node")
      }}
    end)
  end

  defp to_map(%__MODULE__{nodes: nodes, edges: edges, parallel_groups: parallel_groups}) do
    base = %{
      "nodes" => Enum.map(nodes, &node_to_map/1),
      "edges" => Enum.map(edges, &edge_to_map/1)
    }

    if map_size(parallel_groups) > 0 do
      Map.put(base, "parallel_groups", parallel_groups_to_map(parallel_groups))
    else
      base
    end
  end

  defp node_to_map(%Node{} = n) do
    base = %{
      "id" => n.id,
      "name" => n.name,
      "description" => n.description,
      "agent_config" => n.agent_config,
      "prompt" => n.prompt
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()

    # Add produces_work only if true (skip default false)
    base = if n.produces_work, do: Map.put(base, "produces_work", true), else: base

    # Add parallel_group only if set
    if n.parallel_group, do: Map.put(base, "parallel_group", n.parallel_group), else: base
  end

  defp edge_to_map(%Edge{} = e) do
    map = %{"from" => e.from, "to" => e.to}
    map = if e.fan_out, do: Map.put(map, "fan_out", true), else: map
    map = if e.fan_in, do: Map.put(map, "fan_in", true), else: map
    map
  end

  defp parallel_groups_to_map(groups) do
    Map.new(groups, fn {id, %ParallelGroupConfig{} = config} ->
      {id, %{
        "max_concurrency" => config.max_concurrency,
        "entry_node" => config.entry_node,
        "exit_node" => config.exit_node
      }}
    end)
  end
end
