defmodule Orchestrator.ProjectSupervisor do
  @moduledoc """
  Supervises all components for a single project:
  - BeadsWatcher
  - PipelineSupervisor (manages PipelineExecutor processes)
  """

  use Supervisor

  def start_link(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    Supervisor.start_link(__MODULE__, opts, name: via_tuple(project_id))
  end

  defp via_tuple(project_id) do
    {:via, Registry, {Orchestrator.ProjectRegistry, project_id}}
  end

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    beads_dir = Keyword.fetch!(opts, :beads_dir)
    project_path = Keyword.get(opts, :project_path)

    children =
      [
        {Orchestrator.BeadsWatcher,
         project_id: project_id,
         beads_dir: beads_dir,
         name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :beads_watcher}}}},
        {Orchestrator.PipelineSupervisor, project_id: project_id}
      ] ++ blackboard_child(project_id, project_path)

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp blackboard_child(_project_id, nil), do: []

  defp blackboard_child(project_id, project_path) do
    steer_fn = fn container_id, message ->
      Orchestrator.SandboxSupervisor.steer_agent(
        Orchestrator.SandboxSupervisor,
        container_id,
        message
      )
    end

    [
      {Orchestrator.Blackboard,
       project_id: project_id,
       project_path: project_path,
       pubsub: Application.get_env(:orchestrator, :pubsub),
       steer_fn: steer_fn,
       name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :blackboard}}}}
    ]
  end
end
