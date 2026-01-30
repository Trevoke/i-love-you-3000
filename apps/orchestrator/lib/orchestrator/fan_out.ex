defmodule Orchestrator.FanOut do
  @moduledoc """
  Expands fan-out DAG edges into per-bead child chains.

  When a unit with a fan-out outgoing edge completes, the executor calls
  `expand/4` to transform the fan-out entry node into a parent grouping
  with per-bead child chains replicating every node between the fan-out
  and fan-in boundaries.
  """

  alias Orchestrator.{DAG, DAG.Edge, WorkUnit}

  @doc """
  Expands a fan-out edge into per-bead child work units.

  ## Parameters

    - `units` -- current `%{id => WorkUnit}` map
    - `dag` -- the loaded DAG template
    - `source_id` -- ID of the completed unit whose outgoing edge is fan_out
    - `beads` -- list of bead maps, e.g. `[%{"id" => "bead-1", "title" => "Auth"}]`

  ## Returns

    - `{:ok, updated_units_map, list_of_added_unit_ids}`
    - `{:error, reason}` if the fan-out edge or fan-in boundary cannot be found
  """
  @spec expand(map(), DAG.t(), String.t(), [map()]) :: {:ok, map(), [String.t()]} | {:error, term()}
  def expand(units, %DAG{} = dag, source_id, beads) do
    edge_map = Map.new(dag.edges, fn %Edge{from: from} = e -> {from, e} end)
    node_map = Map.new(dag.nodes, fn n -> {n.id, n} end)

    with {:ok, fan_out_edge} <- find_fan_out_edge(edge_map, source_id),
         entry_node_id = fan_out_edge.to,
         {:ok, chain_node_ids, fan_in_target} <- collect_chain(edge_map, entry_node_id, []) do
      # Build child units for each bead
      {added_ids, new_units} =
        Enum.flat_map_reduce(beads, %{}, fn bead, acc ->
          {ids, bead_units} = build_bead_chain(bead, chain_node_ids, node_map, source_id, entry_node_id)
          {ids, Map.merge(acc, bead_units)}
        end)

      # Start with existing units, remove placeholder chain nodes (except entry),
      # add child units, and rewire the fan-in target.
      placeholder_ids_to_remove = chain_node_ids -- [entry_node_id]

      updated =
        units
        |> Map.drop(placeholder_ids_to_remove)
        |> Map.merge(new_units)
        |> rewire_fan_in_target(fan_in_target, entry_node_id, chain_node_ids)

      {:ok, updated, added_ids}
    end
  end

  # Finds the fan_out edge originating from source_id.
  defp find_fan_out_edge(edge_map, source_id) do
    case Map.get(edge_map, source_id) do
      %Edge{fan_out: true} = edge -> {:ok, edge}
      _ -> {:error, :no_fan_out_edge}
    end
  end

  # Walks edges from entry node, collecting node IDs until hitting a fan_in edge.
  # Returns {chain_node_ids, fan_in_target_id}.
  defp collect_chain(edge_map, current_id, acc) do
    acc = acc ++ [current_id]

    case Map.get(edge_map, current_id) do
      %Edge{fan_in: true, to: target_id} ->
        {:ok, acc, target_id}

      %Edge{fan_in: false, to: next_id} when not is_nil(next_id) ->
        collect_chain(edge_map, next_id, acc)

      _ ->
        {:error, :no_fan_in_boundary}
    end
  end

  # Builds the chain of child units for a single bead.
  # Returns {list_of_ids, %{id => WorkUnit}}.
  defp build_bead_chain(bead, chain_node_ids, node_map, source_id, entry_node_id) do
    bead_id = bead["id"]
    bead_data = %{
      "bead_id" => bead_id,
      "bead_title" => bead["title"],
      "bead_description" => bead["description"]
    }

    chain_node_ids
    |> Enum.with_index()
    |> Enum.map_reduce(%{}, fn {node_id, index}, acc ->
      child_id = "#{bead_id}-#{node_id}"
      dag_node = Map.get(node_map, node_id)

      blocked_by =
        if index == 0 do
          [source_id]
        else
          prev_node_id = Enum.at(chain_node_ids, index - 1)
          ["#{bead_id}-#{prev_node_id}"]
        end

      data =
        bead_data
        |> maybe_put_agent_config(dag_node)

      child = %WorkUnit{
        id: child_id,
        title: dag_node && dag_node.name || node_id,
        type: :implement,
        parent: entry_node_id,
        blocked_by: blocked_by,
        data: data,
        status: :pending
      }

      {child_id, Map.put(acc, child_id, child)}
    end)
  end

  defp maybe_put_agent_config(data, %{agent_config: config}) when not is_nil(config) do
    Map.put(data, "agent_config", config)
  end

  defp maybe_put_agent_config(data, _), do: data

  # Updates the fan-in target node so its blocked_by points at the parent
  # (entry node) instead of the last chain node.
  defp rewire_fan_in_target(units, nil, _entry_node_id, _chain_node_ids), do: units

  defp rewire_fan_in_target(units, target_id, entry_node_id, chain_node_ids) do
    case Map.get(units, target_id) do
      nil ->
        units

      target_unit ->
        new_blocked_by =
          Enum.map(target_unit.blocked_by, fn dep ->
            if dep in chain_node_ids, do: entry_node_id, else: dep
          end)
          |> Enum.uniq()

        Map.put(units, target_id, %{target_unit | blocked_by: new_blocked_by})
    end
  end
end
