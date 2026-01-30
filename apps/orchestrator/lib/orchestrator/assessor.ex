defmodule Orchestrator.Assessor do
  @moduledoc """
  Handles assessor agent logic for dynamic work creation.

  When a bead chain completes with needs_followup in its output,
  the assessor evaluates and optionally creates new child chains.
  One level only: assessor-created children cannot request followup.
  """

  alias Orchestrator.{WorkUnit, DAG}

  @doc "Detects if output contains a followup work request."
  @spec detect_followup_request(map()) :: {:followup, [map()]} | nil
  def detect_followup_request(%{"needs_followup" => items}) when is_list(items) and items != [] do
    {:followup, items}
  end

  def detect_followup_request(_), do: nil

  @doc "Creates an assessor work unit as child of the fan-out parent."
  @spec create_assessor_unit(String.t(), String.t(), [map()]) :: WorkUnit.t()
  def create_assessor_unit(parent_id, requesting_unit_id, followup_items) do
    WorkUnit.new(%{
      id: "assessor-#{requesting_unit_id}",
      title: "Assess followup from #{requesting_unit_id}",
      type: :assess,
      parent: parent_id,
      blocked_by: [requesting_unit_id],
      data: %{
        "agent_config" => "assessor",
        "followup_items" => followup_items,
        "requesting_unit" => requesting_unit_id
      }
    })
  end

  @doc "Creates new bead chains from assessor-approved items."
  @spec create_followup_chains(String.t(), String.t(), DAG.t(), [map()]) ::
          {map(), [String.t()]}
  def create_followup_chains(parent_id, assessor_id, dag, approved_items) do
    chain_node_ids = find_chain_nodes(dag, parent_id)
    node_configs = Map.new(dag.nodes, &{&1.id, &1})

    Enum.reduce(approved_items, {%{}, []}, fn item, {units_acc, ids_acc} ->
      item_id = item["id"]

      {chain_ids, chain_units} =
        chain_node_ids
        |> Enum.with_index()
        |> Enum.map(fn {node_id, idx} ->
          child_id = "#{item_id}-#{node_id}"
          dag_node = Map.get(node_configs, node_id)

          blocked_by =
            if idx == 0 do
              [assessor_id]
            else
              prev_node_id = Enum.at(chain_node_ids, idx - 1)
              ["#{item_id}-#{prev_node_id}"]
            end

          unit =
            WorkUnit.new(%{
              id: child_id,
              title: "#{item["title"]} - #{(dag_node && dag_node.name) || node_id}",
              type: :implement,
              parent: parent_id,
              blocked_by: blocked_by,
              data: %{
                "agent_config" => dag_node && dag_node.agent_config,
                "bead_id" => item_id,
                "bead_title" => item["title"],
                "chain_node" => node_id,
                "from_assessor" => true
              }
            })

          {child_id, unit}
        end)
        |> Enum.unzip()

      new_map = Map.new(Enum.zip(chain_ids, chain_units))
      {Map.merge(units_acc, new_map), ids_acc ++ chain_ids}
    end)
  end

  # Walk edges from entry node collecting chain until fan_in or terminal.
  defp find_chain_nodes(dag, entry_id) do
    edge_map = Map.new(dag.edges, &{&1.from, &1})
    do_find_chain(entry_id, edge_map, [])
  end

  defp do_find_chain(node_id, edge_map, acc) do
    acc = acc ++ [node_id]

    case Map.get(edge_map, node_id) do
      %{fan_in: true} -> acc
      %{to: nil} -> acc
      %{to: next_id} -> do_find_chain(next_id, edge_map, acc)
      nil -> acc
    end
  end
end
