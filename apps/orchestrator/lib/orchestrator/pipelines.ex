defmodule Orchestrator.Pipelines do
  @moduledoc """
  Public API for pipeline operations.

  This module provides a clean interface for starting, finding, and stopping
  pipelines without exposing the underlying supervision structure.
  """

  alias Orchestrator.{PipelineExecutor, PipelineSupervisor}

  @doc """
  Starts a new pipeline for the given project and design document.

  Returns {:ok, run_id} on success, {:error, reason} on failure.
  """
  @spec start(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def start(project_path, design_doc, opts \\ []) do
    project_id = Path.basename(project_path)

    case find_pipeline_supervisor(project_id) do
      {:ok, supervisor} ->
        pipeline_opts = Keyword.merge([
          project_path: project_path,
          design_doc: design_doc,
          supervisor: Orchestrator.SandboxSupervisor,
          pubsub: Application.get_env(:orchestrator, :pubsub)
        ], opts)

        PipelineSupervisor.start_pipeline(supervisor, pipeline_opts)

      :not_found ->
        {:error, :project_not_started}
    end
  end

  @doc """
  Finds a running pipeline by its run_id.

  Returns {:ok, pid} if running, :not_running if not found.
  """
  @spec find(String.t()) :: {:ok, pid()} | :not_running
  def find(run_id) do
    case Registry.lookup(Orchestrator.PipelineRegistry, run_id) do
      [{pid, _}] -> {:ok, pid}
      [] -> :not_running
    end
  end

  @doc """
  Lists all running pipelines for a project.

  Returns a list of maps with :run_id and :pid keys.
  """
  @spec list_running(String.t()) :: [%{run_id: String.t(), pid: pid()}]
  def list_running(project_path) do
    Registry.select(Orchestrator.PipelineRegistry, [
      {{:"$1", :"$2", %{project_path: project_path}}, [], [%{run_id: :"$1", pid: :"$2"}]}
    ])
  end

  @doc """
  Stops a running pipeline.

  Returns :ok if stopped, {:error, :not_running} if not found.
  """
  @spec stop(String.t()) :: :ok | {:error, :not_running}
  def stop(run_id) do
    case find(run_id) do
      {:ok, pid} ->
        PipelineExecutor.abort(pid)
        :ok
      :not_running ->
        {:error, :not_running}
    end
  end

  @doc """
  Retries a failed work unit in a parallel group.

  Returns :ok on success, {:error, reason} on failure.
  """
  @spec retry_work_unit(String.t(), String.t(), String.t()) :: :ok | {:error, atom()}
  def retry_work_unit(run_id, group_id, unit_id) do
    case find(run_id) do
      {:ok, pid} ->
        GenServer.call(pid, {:retry_work_unit, group_id, unit_id})
      :not_running ->
        {:error, :pipeline_not_running}
    end
  end

  # Private functions

  defp find_pipeline_supervisor(project_id) do
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :pipeline_supervisor}) do
      [{pid, _}] -> {:ok, pid}
      [] -> :not_found
    end
  end
end
