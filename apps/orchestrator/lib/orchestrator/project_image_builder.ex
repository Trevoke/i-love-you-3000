defmodule Orchestrator.ProjectImageBuilder do
  @moduledoc """
  Handles building project-specific Docker images with a build-fix retry loop.

  Flow:
  1. Spawn agent to analyze plan and write Dockerfile
  2. Agent exits after writing Dockerfile
  3. Orchestrator runs docker build
  4. If build fails, re-spawn agent with error context
  5. Repeat up to max_retries times
  """

  require Logger

  alias Orchestrator.Sandbox.ImageManager
  alias Orchestrator.SandboxSupervisor

  @default_max_retries 3
  @default_agent_timeout 300_000

  @doc """
  Builds a project image with retry loop.

  Options:
  - :max_retries - Maximum build attempts (default: 3)
  - :plan_path - Path to the implementation plan to analyze
  """
  @spec build_with_retry(pid(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def build_with_retry(supervisor, project_path, project_name, opts \\ []) do
    max_retries = Keyword.get(opts, :max_retries, @default_max_retries)
    plan_path = Keyword.get(opts, :plan_path)

    do_build_loop(supervisor, project_path, project_name, plan_path, max_retries, nil)
  end

  defp do_build_loop(_supervisor, _project_path, _project_name, _plan_path, 0, last_error) do
    Logger.error("Project image build failed after max retries")
    {:error, {:max_retries_exceeded, last_error}}
  end

  defp do_build_loop(supervisor, project_path, project_name, plan_path, retries_left, previous_error) do
    # Step 1: Spawn agent to write/fix Dockerfile
    prompt = build_prompt(plan_path, previous_error)

    case spawn_and_wait_for_agent(supervisor, project_path, prompt) do
      :ok ->
        # Step 2: Try to build the image
        case ImageManager.build_project_image(project_path, project_name) do
          :ok ->
            Logger.info("Project image built successfully")
            :ok

          {:error, {:build_failed, _exit_code, output}} ->
            Logger.warning("Build failed, #{retries_left - 1} retries remaining")
            do_build_loop(supervisor, project_path, project_name, plan_path, retries_left - 1, output)

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  defp build_prompt(plan_path, nil) do
    """
    You are a Docker image builder agent. Your task is to create a project-specific Dockerfile.

    1. Read the implementation plan at: #{plan_path || "docs/plans/ (find the most recent)"}
    2. Identify all required tools and dependencies
    3. Write a Dockerfile to .i-love-you-3000/Dockerfile that:
       - Extends FROM orchestrator-agent
       - Installs all required dependencies
       - Keeps the image minimal

    Write the Dockerfile and exit when done.
    """
  end

  defp build_prompt(plan_path, previous_error) do
    """
    You are a Docker image builder agent. The previous Dockerfile build FAILED.

    Build error:
    ```
    #{previous_error}
    ```

    Fix the Dockerfile at .i-love-you-3000/Dockerfile to resolve this error.

    Original plan: #{plan_path || "docs/plans/ (find the most recent)"}

    Update the Dockerfile and exit when done.
    """
  end

  @doc """
  Spawns an image builder agent and waits for it to complete.

  Options:
  - :timeout - Maximum time to wait for agent completion (default: 300_000ms / 5 minutes)

  Returns:
  - :ok if agent exits with code 0
  - {:error, {:spawn_failed, reason}} if spawn fails
  - {:error, {:agent_failed, reason}} if agent exits with non-zero code
  - {:error, :timeout} if agent doesn't complete within timeout
  - {:error, :container_not_found} if container disappears
  """
  @spec spawn_and_wait_for_agent(pid(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def spawn_and_wait_for_agent(supervisor, project_path, prompt, opts \\ []) do
    project_id = Path.basename(project_path)
    timeout = Keyword.get(opts, :timeout, @default_agent_timeout)

    case SandboxSupervisor.spawn_image_builder(
           supervisor,
           project_id: project_id,
           codebase_path: project_path,
           acceptance_criteria: prompt
         ) do
      {:ok, container} ->
        wait_for_agent_completion(supervisor, container.id, timeout)

      {:error, reason} ->
        {:error, {:spawn_failed, reason}}
    end
  end

  defp wait_for_agent_completion(supervisor, container_id, timeout) do
    start_time = System.monotonic_time(:millisecond)
    do_wait_for_completion(supervisor, container_id, start_time, timeout)
  end

  defp do_wait_for_completion(supervisor, container_id, start_time, timeout) do
    elapsed = System.monotonic_time(:millisecond) - start_time

    if elapsed > timeout do
      {:error, :timeout}
    else
      case SandboxSupervisor.get_container(supervisor, container_id) do
        {:ok, %{status: :terminated, terminated_reason: {:exit, 0}}} ->
          :ok

        {:ok, %{status: :terminated, terminated_reason: reason}} ->
          {:error, {:agent_failed, reason}}

        {:ok, %{status: status}} when status in [:running, :idle, :pending] ->
          Process.sleep(100)
          do_wait_for_completion(supervisor, container_id, start_time, timeout)

        {:error, :not_found} ->
          {:error, :container_not_found}
      end
    end
  end
end
