defmodule Orchestrator.AgentConfig do
  @moduledoc """
  Manages agent configuration files.

  Configs stored as JSON in <project>/.i-love-you-3000/agents/<name>.json
  """

  @type t :: %__MODULE__{
          name: String.t(),
          type: :lead | :worker | :image_builder,
          system_prompt: String.t() | nil,
          skills: [String.t()],
          requires_approval: boolean(),
          on_failure_prompt: String.t() | nil
        }

  defstruct [
    :name,
    :type,
    :system_prompt,
    :on_failure_prompt,
    skills: [],
    requires_approval: false
  ]

  @doc """
  Returns the orchestrator directory for a project.
  """
  def orchestrator_dir(project_path) do
    Path.join(project_path, ".i-love-you-3000")
  end

  @doc """
  Saves an agent config to disk.

  project_path is the root of the project (e.g., ~/src/projects/my-project)
  """
  @spec save(t(), String.t()) :: :ok | {:error, term()}
  def save(%__MODULE__{} = config, project_path) do
    dir = Path.join(orchestrator_dir(project_path), "agents")
    File.mkdir_p!(dir)

    path = config_path(config.name, project_path)
    content = Jason.encode!(to_map(config), pretty: true)

    case File.write(path, content) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes an agent config by name.
  """
  @spec delete(String.t(), String.t()) :: :ok | {:error, :not_found | term()}
  def delete(name, project_path) do
    path = config_path(name, project_path)

    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Lists all agent configs for a project.
  """
  @spec list(String.t()) :: [t()]
  def list(project_path) do
    dir = Path.join(orchestrator_dir(project_path), "agents")

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.map(&String.replace_suffix(&1, ".json", ""))
        |> Enum.map(&load(&1, project_path))
        |> Enum.filter(&match?({:ok, _}, &1))
        |> Enum.map(fn {:ok, config} -> config end)

      {:error, :enoent} ->
        []
    end
  end

  @doc """
  Loads an agent config by name from a project.
  """
  @spec load(String.t(), String.t()) :: {:ok, t()} | {:error, :not_found | term()}
  def load(name, project_path) do
    path = config_path(name, project_path)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, from_map(data)}
          {:error, reason} -> {:error, reason}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp config_path(name, project_path) do
    Path.join([orchestrator_dir(project_path), "agents", "#{name}.json"])
  end

  defp from_map(data) do
    %__MODULE__{
      name: data["name"],
      type: String.to_existing_atom(data["type"]),
      system_prompt: data["system_prompt"],
      skills: data["skills"] || [],
      requires_approval: data["requires_approval"] || false,
      on_failure_prompt: data["on_failure_prompt"]
    }
  end

  defp to_map(%__MODULE__{} = config) do
    map = %{
      "name" => config.name,
      "type" => Atom.to_string(config.type),
      "system_prompt" => config.system_prompt,
      "skills" => config.skills
    }

    map = if config.requires_approval, do: Map.put(map, "requires_approval", true), else: map

    map =
      if config.on_failure_prompt,
        do: Map.put(map, "on_failure_prompt", config.on_failure_prompt),
        else: map

    map
  end
end
