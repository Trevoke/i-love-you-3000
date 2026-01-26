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

  @package_manifest_files [
    "package.json",
    "mix.exs",
    "Cargo.toml",
    "pyproject.toml",
    "requirements.txt",
    "go.mod",
    "Gemfile",
    "build.gradle",
    "pom.xml"
  ]

  @doc """
  Gathers all context files needed by the image builder agent.

  Returns a map with:
  - requirements: contents of .i-love-you-3000/requirements.txt
  - claude_md: contents of CLAUDE.md
  - agents_md: contents of AGENTS.md
  - hooks_config: hooks section from .claude/settings.json
  - hook_scripts: map of filename => content for all files in .claude/hooks/
  - agent_configs: map of filename => parsed JSON for all .json files in .i-love-you-3000/agents/
  - package_manifests: map of filename => content for package manifest files (package.json, mix.exs, etc.)
  """
  @spec gather_context(String.t()) :: map()
  def gather_context(project_path) do
    orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
    claude_dir = Path.join(project_path, ".claude")

    %{
      requirements: read_file_or_empty(Path.join(orchestrator_dir, "requirements.txt")),
      claude_md: read_file_or_empty(Path.join(project_path, "CLAUDE.md")),
      agents_md: read_file_or_empty(Path.join(project_path, "AGENTS.md")),
      hooks_config: read_hooks_config(claude_dir),
      hook_scripts: read_hook_scripts(claude_dir),
      agent_configs: read_agent_configs(orchestrator_dir),
      package_manifests: read_package_manifests(project_path)
    }
  end

  @doc """
  Builds a project image with retry loop.

  Options:
  - :max_retries - Maximum build attempts (default: 3)
  """
  @spec build_with_retry(pid(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def build_with_retry(supervisor, project_path, project_name, opts \\ []) do
    max_retries = Keyword.get(opts, :max_retries, @default_max_retries)

    do_build_loop(supervisor, project_path, project_name, max_retries, nil)
  end

  defp do_build_loop(_supervisor, _project_path, _project_name, 0, last_feedback) do
    Logger.error("Project image build failed after max retries")
    {:error, {:max_retries_exceeded, last_feedback}}
  end

  defp do_build_loop(supervisor, project_path, project_name, retries_left, previous_feedback) do
    # Step 1: Gather context and build prompt
    context = gather_context(project_path)
    prompt = build_prompt(project_path, context, previous_feedback)

    case spawn_and_wait_for_agent(supervisor, project_path, prompt) do
      :ok ->
        # Step 2: Try to build the image
        case ImageManager.build_project_image(project_path, project_name) do
          :ok ->
            # Step 3: Verify tools from manifest
            image_name = ImageManager.project_image_name(project_name)

            case verify_image(image_name, project_path) do
              :ok ->
                Logger.info("Project image built and verified successfully")
                :ok

              {:error, {:verification_failed, failures}} ->
                Logger.warning("Verification failed, #{retries_left - 1} retries remaining")
                feedback = format_verification_failures(failures)
                do_build_loop(supervisor, project_path, project_name, retries_left - 1, feedback)
            end

          {:error, {:build_failed, _exit_code, output}} ->
            Logger.warning("Build failed, #{retries_left - 1} retries remaining")
            do_build_loop(supervisor, project_path, project_name, retries_left - 1, output)

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Builds the prompt for the image builder agent with rich context.
  """
  @spec build_prompt(String.t(), map(), String.t() | nil) :: String.t()
  def build_prompt(project_path, context, previous_feedback) do
    sections = [
      "You are an image builder agent. Analyze this project and create a Dockerfile that includes ALL tools needed.",
      "",
      build_project_context_section(context),
      build_requirements_section(context),
      build_agent_configs_section(context),
      build_package_manifests_section(context),
      build_hooks_section(context),
      build_previous_feedback_section(previous_feedback),
      """
      ## Instructions

      1. Analyze all inputs to identify ALL required tools and runtimes
      2. Write Dockerfile to .i-love-you-3000/Dockerfile (FROM orchestrator-agent)
      3. Write .i-love-you-3000/manifest.json listing each tool with its verify command:
         ```json
         {
           "tools": [
             {"name": "tool-name", "verify": "tool-name --version"}
           ]
         }
         ```
      4. Exit when done

      DO NOT attempt to build or test the image - the orchestrator handles that.

      Project path: #{project_path}
      """
    ]

    sections
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp build_project_context_section(%{claude_md: claude_md, agents_md: agents_md}) do
    parts = []

    parts =
      if claude_md != "" do
        parts ++ ["### CLAUDE.md\n#{claude_md}"]
      else
        parts
      end

    parts =
      if agents_md != "" do
        parts ++ ["### AGENTS.md\n#{agents_md}"]
      else
        parts
      end

    if parts != [] do
      "## Project Context\n\n" <> Enum.join(parts, "\n\n")
    else
      ""
    end
  end

  defp build_requirements_section(%{requirements: ""}) do
    "## Explicit Requirements\n\nNo requirements.txt found. Create one if you discover dependencies."
  end

  defp build_requirements_section(%{requirements: requirements}) do
    """
    ## Explicit Requirements
    ```
    #{requirements}
    ```
    """
  end

  defp build_agent_configs_section(%{agent_configs: configs}) when configs == %{}, do: ""

  defp build_agent_configs_section(%{agent_configs: configs}) do
    config_parts =
      Enum.map(configs, fn {name, config} ->
        "### #{name}\n```json\n#{Jason.encode!(config, pretty: true)}\n```"
      end)

    "## Agent Configurations\n\n" <> Enum.join(config_parts, "\n\n")
  end

  defp build_package_manifests_section(%{package_manifests: manifests}) when manifests == %{},
    do: ""

  defp build_package_manifests_section(%{package_manifests: manifests}) do
    manifest_parts =
      Enum.map(manifests, fn {name, content} ->
        "### #{name}\n```\n#{content}\n```"
      end)

    "## Package Manifests\n\n" <> Enum.join(manifest_parts, "\n\n")
  end

  defp build_hooks_section(%{hooks_config: config, hook_scripts: scripts})
       when config == %{} and scripts == %{} do
    ""
  end

  defp build_hooks_section(%{hooks_config: config, hook_scripts: scripts}) do
    parts = ["## Claude Hooks Config"]

    parts =
      if config != %{} do
        parts ++ ["```json\n#{Jason.encode!(config, pretty: true)}\n```"]
      else
        parts
      end

    parts =
      if scripts != %{} do
        script_parts =
          Enum.map(scripts, fn {name, content} ->
            "### #{name}\n```\n#{content}\n```"
          end)

        parts ++ ["## Hook Scripts\n"] ++ script_parts
      else
        parts
      end

    Enum.join(parts, "\n\n")
  end

  defp build_previous_feedback_section(nil), do: ""

  defp build_previous_feedback_section(feedback) do
    """
    ## Previous Feedback
    The last build attempt FAILED with:
    ```
    #{feedback}
    ```
    Fix the Dockerfile to resolve this error.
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

  @doc """
  Verifies a single tool is available in the given image.

  Runs the tool's verify command in a throwaway container.

  Returns:
  - :ok if command exits with code 0
  - {:error, {name, command, output}} if command fails
  """
  @spec verify_tool(String.t(), map()) :: :ok | {:error, {String.t(), String.t(), String.t()}}
  def verify_tool(image_name, %{"name" => name, "verify" => command}) do
    case System.cmd("docker", ["run", "--rm", image_name, "sh", "-c", command],
           stderr_to_stdout: true
         ) do
      {_output, 0} -> :ok
      {output, _exit_code} -> {:error, {name, command, output}}
    end
  end

  @doc """
  Verifies all tools from the manifest are available in the image.

  Returns:
  - :ok if no manifest or all tools verify
  - {:error, {:verification_failed, failures}} if any tools fail
  """
  @spec verify_image(String.t(), String.t()) :: :ok | {:error, {:verification_failed, list()}}
  def verify_image(image_name, project_path) do
    case read_manifest(project_path) do
      {:ok, %{"tools" => tools}} when is_list(tools) and tools != [] ->
        failures =
          tools
          |> Enum.map(&verify_tool(image_name, &1))
          |> Enum.filter(&match?({:error, _}, &1))

        case failures do
          [] -> :ok
          _ -> {:error, {:verification_failed, failures}}
        end

      {:ok, _} ->
        # No tools key or empty tools list
        :ok

      {:error, :not_found} ->
        # No manifest = nothing to verify
        :ok

      {:error, _reason} ->
        # Invalid manifest - treat as nothing to verify
        :ok
    end
  end

  @doc """
  Formats verification failures as human-readable feedback for the agent.
  """
  @spec format_verification_failures(list()) :: String.t()
  def format_verification_failures([]), do: ""

  def format_verification_failures(failures) do
    failure_lines =
      failures
      |> Enum.map(fn {:error, {name, command, output}} ->
        """
        - #{name}: Command `#{command}` failed:
          #{String.trim(output)}
        """
      end)
      |> Enum.join("\n")

    """
    ## Verification Failures

    The image built successfully but these tools failed verification:

    #{failure_lines}
    """
  end

  @doc """
  Reads and parses the manifest.json file from a project.

  Returns:
  - {:ok, manifest} on success
  - {:error, :not_found} if file doesn't exist
  - {:error, reason} if JSON parsing fails
  """
  @spec read_manifest(String.t()) :: {:ok, map()} | {:error, term()}
  def read_manifest(project_path) do
    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])

    case File.read(manifest_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, data}
          {:error, reason} -> {:error, reason}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp read_file_or_empty(path) do
    case File.read(path) do
      {:ok, content} -> content
      {:error, _} -> ""
    end
  end

  defp read_hooks_config(claude_dir) do
    settings_path = Path.join(claude_dir, "settings.json")

    case File.read(settings_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"hooks" => hooks}} -> hooks
          _ -> %{}
        end

      {:error, _} ->
        %{}
    end
  end

  defp read_hook_scripts(claude_dir) do
    hooks_dir = Path.join(claude_dir, "hooks")

    case File.ls(hooks_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&File.regular?(Path.join(hooks_dir, &1)))
        |> Enum.reduce(%{}, fn file, acc ->
          path = Path.join(hooks_dir, file)

          case File.read(path) do
            {:ok, content} -> Map.put(acc, file, content)
            {:error, _} -> acc
          end
        end)

      {:error, _} ->
        %{}
    end
  end

  defp read_agent_configs(orchestrator_dir) do
    agents_dir = Path.join(orchestrator_dir, "agents")

    case File.ls(agents_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.reduce(%{}, fn file, acc ->
          path = Path.join(agents_dir, file)

          case File.read(path) do
            {:ok, content} ->
              case Jason.decode(content) do
                {:ok, config} -> Map.put(acc, file, config)
                {:error, _} -> acc
              end

            {:error, _} ->
              acc
          end
        end)

      {:error, _} ->
        %{}
    end
  end

  defp read_package_manifests(project_path) do
    @package_manifest_files
    |> Enum.reduce(%{}, fn file, acc ->
      path = Path.join(project_path, file)

      case File.read(path) do
        {:ok, content} -> Map.put(acc, file, content)
        {:error, _} -> acc
      end
    end)
  end
end
