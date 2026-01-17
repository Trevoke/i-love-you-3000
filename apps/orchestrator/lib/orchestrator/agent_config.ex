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
end
