defmodule Orchestrator do
  @moduledoc """
  Main interface for the orchestrator.
  """

  @doc """
  Starts monitoring a project.
  """
  def start_project(project_id, codebase_path) do
    beads_dir = Path.join(codebase_path, ".beads")

    DynamicSupervisor.start_child(
      Orchestrator.ProjectsSupervisor,
      {Orchestrator.ProjectSupervisor,
       project_id: project_id, beads_dir: beads_dir, project_path: codebase_path}
    )
  end

  @doc """
  Gets the BeadsWatcher for a project.
  """
  def get_beads_watcher(project_id) do
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :beads_watcher}) do
      [{pid, _}] -> {:ok, pid}
      [] -> {:error, :not_found}
    end
  end
end
