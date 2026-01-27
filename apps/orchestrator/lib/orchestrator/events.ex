defmodule Orchestrator.Events do
  @moduledoc """
  Event factory for pipeline and parallel group events.

  These events are broadcast via PubSub and consumed by LiveView for UI updates.
  """

  @doc "Unit started execution at a node"
  def work_unit_started(run_id, group_id, unit_id, node_id, container_id) do
    {:work_unit_started, run_id, group_id, unit_id, node_id, container_id}
  end

  @doc "Unit advanced from one node to next"
  def work_unit_advanced(run_id, group_id, unit_id, from_node, to_node) do
    {:work_unit_advanced, run_id, group_id, unit_id, from_node, to_node}
  end

  @doc "Unit finished (completed or failed)"
  def work_unit_finished(run_id, group_id, unit_id, status) do
    {:work_unit_finished, run_id, group_id, unit_id, status}
  end

  @doc "Parallel group finished processing all units"
  def parallel_group_finished(run_id, group_id, stats) do
    {:parallel_group_finished, run_id, group_id, stats}
  end
end
