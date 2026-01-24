defmodule OrchestratorTui.RecentProjects do
  @moduledoc """
  Manages recent projects list stored in ~/.config/orchestrator/recent.json
  """

  @default_path "~/.config/orchestrator/recent.json"
  @max_recent 10

  @type project :: %{path: String.t(), last_opened: String.t()}

  @doc """
  Returns the default storage path.
  """
  @spec default_path() :: String.t()
  def default_path, do: Path.expand(@default_path)

  @doc """
  Lists recent projects, most recent first.
  """
  @spec list(String.t()) :: [project()]
  def list(path \\ default_path()) do
    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"recent" => recent}} ->
            recent
            |> Enum.map(&atomize_keys/1)
            |> Enum.sort_by(& &1.last_opened, :desc)

          _ ->
            []
        end

      {:error, _} ->
        []
    end
  end

  @doc """
  Adds a project to the recent list.
  """
  @spec add(String.t(), String.t()) :: :ok | {:error, term()}
  def add(project_path, storage_path \\ default_path()) do
    projects = list(storage_path)

    now = DateTime.utc_now() |> DateTime.to_iso8601()
    new_entry = %{path: project_path, last_opened: now}

    updated =
      [new_entry | Enum.reject(projects, &(&1.path == project_path))]
      |> Enum.take(@max_recent)

    with {:ok, content} <-
           Jason.encode(%{"recent" => updated, "max_recent" => @max_recent}, pretty: true),
         :ok <- storage_path |> Path.dirname() |> File.mkdir_p(),
         :ok <- File.write(storage_path, content) do
      :ok
    end
  end

  defp atomize_keys(map) do
    Map.new(map, fn {k, v} -> {String.to_atom(k), v} end)
  end
end
