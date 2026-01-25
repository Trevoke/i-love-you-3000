defmodule Orchestrator.Sandbox.ImageManager do
  @moduledoc """
  Manages Docker images for sandbox containers.

  Ensures required images exist before spawning agents, building them
  automatically if missing.
  """

  require Logger

  @default_image "orchestrator-agent"
  @dockerfile_dir "docker/orchestrator"

  @doc """
  Returns the default image name for orchestrator agents.
  """
  def default_image, do: @default_image

  @doc """
  Returns the image name for a project-specific image.
  """
  @spec project_image_name(String.t()) :: String.t()
  def project_image_name(project_name) do
    sanitized =
      project_name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9-]/, "-")
      |> String.replace(~r/-+/, "-")
      |> String.trim("-")

    "orchestrator-agent-#{sanitized}"
  end

  @doc """
  Returns the path where a project's Dockerfile should be located.
  """
  @spec project_dockerfile_path(String.t()) :: String.t()
  def project_dockerfile_path(project_path) do
    Path.join([project_path, ".i-love-you-3000", "Dockerfile"])
  end

  @doc """
  Checks if a project-specific image exists.
  """
  @spec project_image_exists?(String.t()) :: boolean()
  def project_image_exists?(project_name) do
    image_exists?(project_image_name(project_name))
  end

  @doc """
  Returns the appropriate image name for a project.
  Uses project-specific image if it exists, otherwise falls back to default.
  """
  @spec image_for_project(String.t()) :: String.t()
  def image_for_project(project_name) do
    if project_image_exists?(project_name) do
      project_image_name(project_name)
    else
      default_image()
    end
  end

  @doc """
  Builds a project-specific image from the project's Dockerfile.
  Returns :ok on success, {:error, reason} on failure.
  """
  @spec build_project_image(String.t(), String.t()) :: :ok | {:error, term()}
  def build_project_image(project_path, project_name) do
    dockerfile_path = project_dockerfile_path(project_path)
    dockerfile_dir = Path.dirname(dockerfile_path)

    if File.exists?(dockerfile_path) do
      image_name = project_image_name(project_name)
      Logger.info("Building project image '#{image_name}' from #{dockerfile_dir}")

      # Capture output as a string for error messages
      # Use a collecting stream that both outputs to stdout and accumulates
      {output, exit_code} =
        System.cmd("docker", ["build", "-t", image_name, dockerfile_dir],
          stderr_to_stdout: true
        )

      # Stream output to logs for visibility
      if output != "", do: Logger.debug("Docker build output:\n#{output}")

      case exit_code do
        0 ->
          Logger.info("Project image '#{image_name}' built successfully")
          :ok

        _ ->
          Logger.error("Failed to build project image: exit code #{exit_code}")
          {:error, {:build_failed, exit_code, output}}
      end
    else
      {:error, :dockerfile_not_found}
    end
  end

  @doc """
  Ensures the orchestrator-agent image exists, building it if necessary.

  Returns :ok if the image exists or was built successfully.
  Returns {:error, reason} if the image couldn't be built.
  """
  @spec ensure_image(String.t()) :: :ok | {:error, term()}
  def ensure_image(image_name \\ @default_image) do
    if image_exists?(image_name) do
      :ok
    else
      Logger.info("Docker image '#{image_name}' not found, building...")
      build_image(image_name)
    end
  end

  @doc """
  Checks if a Docker image exists locally.
  """
  @spec image_exists?(String.t()) :: boolean()
  def image_exists?(image_name) do
    case System.cmd("docker", ["images", "-q", image_name], stderr_to_stdout: true) do
      {output, 0} ->
        String.trim(output) != ""

      _ ->
        false
    end
  end

  @doc """
  Builds the orchestrator-agent Docker image.
  """
  @spec build_image(String.t()) :: :ok | {:error, term()}
  def build_image(image_name \\ @default_image) do
    dockerfile_path = find_dockerfile_dir()

    case dockerfile_path do
      nil ->
        {:error, :dockerfile_not_found}

      path ->
        Logger.info("Building Docker image '#{image_name}' from #{path}")

        case System.cmd("docker", ["build", "-t", image_name, path],
               stderr_to_stdout: true,
               into: IO.stream(:stdio, :line)
             ) do
          {_, 0} ->
            Logger.info("Docker image '#{image_name}' built successfully")
            :ok

          {output, exit_code} ->
            Logger.error("Failed to build Docker image '#{image_name}': exit code #{exit_code}")
            {:error, {:build_failed, exit_code, output}}
        end
    end
  end

  # Find the Dockerfile directory by searching common locations
  defp find_dockerfile_dir do
    # Try relative to the orchestrator app
    app_dir = Application.app_dir(:orchestrator, "")

    candidates = [
      # From _build directory, go up to project root
      Path.join([app_dir, "..", "..", "..", "..", @dockerfile_dir]),
      # Direct path for development
      @dockerfile_dir,
      # From current working directory
      Path.join(File.cwd!(), @dockerfile_dir)
    ]

    Enum.find(candidates, fn path ->
      expanded = Path.expand(path)
      File.exists?(Path.join(expanded, "Dockerfile"))
    end)
    |> case do
      nil -> nil
      path -> Path.expand(path)
    end
  end
end
