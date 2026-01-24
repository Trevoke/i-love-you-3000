defmodule OrchestratorWeb.RecentProjects do
  @moduledoc """
  Manages recent project history stored in ~/.config/orchestrator/recent.json
  """

  defstruct [:path, :timestamp]

  @default_config_dir Path.expand("~/.config/orchestrator")

  def list do
    case File.read(recent_file()) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, projects} -> Enum.map(projects, &to_struct/1) |> Enum.reject(&is_nil/1)
          _ -> []
        end

      _ ->
        []
    end
  end

  def add(path) do
    projects = list()
    expanded_path = Path.expand(path)
    timestamp = DateTime.utc_now() |> DateTime.to_iso8601()
    new_project = %__MODULE__{path: expanded_path, timestamp: timestamp}

    updated =
      [new_project | Enum.reject(projects, &(&1.path == expanded_path))]
      |> Enum.take(20)

    config_dir = config_dir()
    File.mkdir_p!(config_dir)
    File.write!(recent_file(), Jason.encode!(Enum.map(updated, &to_map/1)))
    :ok
  end

  def remove(paths) when is_list(paths) do
    projects = list()
    paths_set = MapSet.new(paths)

    updated = Enum.reject(projects, &(&1.path in paths_set))

    config_dir = config_dir()
    File.mkdir_p!(config_dir)
    File.write!(recent_file(), Jason.encode!(Enum.map(updated, &to_map/1)))
    :ok
  end

  defp config_dir do
    Application.get_env(:orchestrator_web, :config_dir, @default_config_dir)
  end

  defp recent_file do
    Path.join(config_dir(), "recent.json")
  end

  defp to_struct(%{"path" => path, "timestamp" => ts}), do: %__MODULE__{path: path, timestamp: ts}
  defp to_struct(_), do: nil

  defp to_map(%__MODULE__{path: path, timestamp: ts}), do: %{"path" => path, "timestamp" => ts}
end
