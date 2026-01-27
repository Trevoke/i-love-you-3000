defmodule Orchestrator.PipelineSupervisor do
  @moduledoc """
  DynamicSupervisor for PipelineExecutor processes within a project.

  Each project has its own PipelineSupervisor, allowing multiple pipelines
  to run concurrently for the same project.
  """

  use DynamicSupervisor

  def start_link(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    DynamicSupervisor.start_link(__MODULE__, opts, name: via_tuple(project_id))
  end

  defp via_tuple(project_id) do
    {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :pipeline_supervisor}}}
  end

  @impl true
  def init(_opts) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end

  @doc """
  Starts a new pipeline under this supervisor.

  Returns {:ok, run_id} on success, {:error, reason} on failure.
  """
  def start_pipeline(supervisor, opts) do
    child_spec = {Orchestrator.PipelineExecutor, opts}

    case DynamicSupervisor.start_child(supervisor, child_spec) do
      {:ok, pid} ->
        state = Orchestrator.PipelineExecutor.get_state(pid)
        {:ok, state.run_id}
      {:error, reason} ->
        {:error, reason}
    end
  end
end
