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

  @default_max_retries 3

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

  # TODO: Implement in Task 6
  defp spawn_and_wait_for_agent(_supervisor, _project_path, _prompt) do
    :ok
  end
end
