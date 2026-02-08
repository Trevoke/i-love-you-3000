defmodule Orchestrator.Events do
  @moduledoc """
  Event factory for pipeline events.

  These events are broadcast via PubSub and consumed by LiveView for UI updates.
  """

  @doc "A work unit started execution"
  def work_unit_started(run_id, unit_id, container_id) do
    {:work_unit_started, run_id, unit_id, container_id}
  end

  @doc "A work unit completed"
  def work_unit_completed(run_id, unit_id) do
    {:work_unit_completed, run_id, unit_id}
  end

  @doc "A work unit failed"
  def work_unit_failed(run_id, unit_id, error) do
    {:work_unit_failed, run_id, unit_id, error}
  end

  @doc "A parent grouping completed (all children terminal)"
  def grouping_complete(run_id, parent_id) do
    {:grouping_complete, run_id, parent_id}
  end

  @doc "New work units were added to the tree"
  def units_added(run_id, unit_ids) do
    {:units_added, run_id, unit_ids}
  end

  @doc "Pipeline run completed (root grouping done)"
  def run_complete(run_id, stats) do
    {:run_complete, run_id, stats}
  end

  @doc "A blackboard entry was created"
  def blackboard_entry_created(project_id, entry_id) do
    {:blackboard_entry_created, project_id, entry_id}
  end

  @doc "A blackboard entry was updated"
  def blackboard_entry_updated(project_id, entry_id, summary) do
    {:blackboard_entry_updated, project_id, entry_id, summary}
  end

  @doc "Run entries were promoted to project scope"
  def blackboard_run_promoted(project_id, run_id) do
    {:blackboard_run_promoted, project_id, run_id}
  end
end
