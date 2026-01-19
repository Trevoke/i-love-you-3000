defmodule Orchestrator.ProjectSettings do
  @moduledoc """
  Manages project-level settings in .i-love-you-3000/settings.json
  """

  @settings_file "settings.json"
  @default_max_workers 3

  defstruct max_workers: @default_max_workers

  @type t :: %__MODULE__{
          max_workers: non_neg_integer()
        }

  @doc """
  Loads project settings, returning defaults if file doesn't exist.
  """
  @spec load(String.t()) :: t()
  def load(project_path) do
    path = settings_path(project_path)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> from_map(data)
          _ -> %__MODULE__{}
        end

      {:error, _} ->
        %__MODULE__{}
    end
  end

  @doc """
  Saves project settings.
  """
  @spec save(String.t(), t()) :: :ok | {:error, term()}
  def save(project_path, %__MODULE__{} = settings) do
    path = settings_path(project_path)
    dir = Path.dirname(path)
    File.mkdir_p!(dir)

    content = Jason.encode!(to_map(settings), pretty: true)
    File.write(path, content)
  end

  defp settings_path(project_path) do
    Path.join([project_path, ".i-love-you-3000", @settings_file])
  end

  defp from_map(data) do
    %__MODULE__{
      max_workers: data["max_workers"] || @default_max_workers
    }
  end

  defp to_map(%__MODULE__{} = settings) do
    %{"max_workers" => settings.max_workers}
  end
end
