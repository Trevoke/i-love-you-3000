defmodule Orchestrator.AgentConfig do
  @moduledoc """
  Manages agent configuration files.

  Configs stored as JSON in ~/.i-love-you-3000/agents/<name>.json
  """

  @type t :: %__MODULE__{
          name: String.t(),
          type: :lead | :worker | :image_builder,
          system_prompt: String.t() | nil,
          skills: [String.t()]
        }

  defstruct [:name, :type, :system_prompt, skills: []]

  @default_base_dir Path.join(System.user_home!(), ".i-love-you-3000")

  @doc """
  Saves an agent config to disk.
  """
  @spec save(t(), String.t()) :: :ok | {:error, term()}
  def save(%__MODULE__{} = config, base_dir \\ @default_base_dir) do
    dir = Path.join(base_dir, "agents")
    File.mkdir_p!(dir)

    path = config_path(config.name, base_dir)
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
  def delete(name, base_dir \\ @default_base_dir) do
    path = config_path(name, base_dir)

    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Lists all agent configs.
  """
  @spec list(String.t()) :: [t()]
  def list(base_dir \\ @default_base_dir) do
    dir = Path.join(base_dir, "agents")

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.map(&String.replace_suffix(&1, ".json", ""))
        |> Enum.map(&load(&1, base_dir))
        |> Enum.filter(&match?({:ok, _}, &1))
        |> Enum.map(fn {:ok, config} -> config end)

      {:error, :enoent} ->
        []
    end
  end

  @doc """
  Loads an agent config by name.
  """
  @spec load(String.t(), String.t()) :: {:ok, t()} | {:error, :not_found | term()}
  def load(name, base_dir \\ @default_base_dir) do
    path = config_path(name, base_dir)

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

  defp config_path(name, base_dir) do
    Path.join([base_dir, "agents", "#{name}.json"])
  end

  defp from_map(data) do
    %__MODULE__{
      name: data["name"],
      type: String.to_existing_atom(data["type"]),
      system_prompt: data["system_prompt"],
      skills: data["skills"] || []
    }
  end

  defp to_map(%__MODULE__{} = config) do
    %{
      "name" => config.name,
      "type" => Atom.to_string(config.type),
      "system_prompt" => config.system_prompt,
      "skills" => config.skills
    }
  end
end
