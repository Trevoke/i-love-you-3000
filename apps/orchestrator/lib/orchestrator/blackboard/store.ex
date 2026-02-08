defmodule Orchestrator.Blackboard.Store do
  @moduledoc """
  File-based persistence for blackboard entries.

  Project entries:  .ilyk3k/blackboard/entries/{id}.json
  Run entries:      .ilyk3k/runs/{run_id}/blackboard/entries/{id}.json
  """

  alias Orchestrator.Blackboard.Entry

  @blackboard_dir ".ilyk3k/blackboard"
  @runs_dir ".ilyk3k/runs"

  @spec save_entry(String.t(), String.t() | nil, Entry.t()) :: :ok
  def save_entry(project_path, run_id, %Entry{} = entry) do
    dir = entries_dir(project_path, run_id)
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{entry.id}.json")
    File.write!(path, Jason.encode!(Entry.to_map(entry), pretty: true))
    :ok
  end

  @spec load_entry(String.t(), String.t() | nil, String.t()) :: {:ok, Entry.t()} | {:error, :not_found}
  def load_entry(project_path, run_id, entry_id) do
    path = Path.join(entries_dir(project_path, run_id), "#{entry_id}.json")

    case File.read(path) do
      {:ok, content} ->
        {:ok, content |> Jason.decode!() |> Entry.from_map()}

      {:error, _} ->
        {:error, :not_found}
    end
  end

  @spec list_entries(String.t(), String.t() | nil) :: [Entry.t()]
  def list_entries(project_path, run_id) do
    dir = entries_dir(project_path, run_id)

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.map(fn file ->
          Path.join(dir, file) |> File.read!() |> Jason.decode!() |> Entry.from_map()
        end)

      {:error, :enoent} ->
        []
    end
  end

  @spec search(String.t(), String.t() | nil, String.t()) :: [Entry.t()]
  def search(project_path, run_id, query) do
    query_down = String.downcase(query)

    project_entries = list_entries(project_path, nil)
    run_entries = if run_id, do: list_entries(project_path, run_id), else: []

    (project_entries ++ run_entries)
    |> Enum.filter(&matches_query?(&1, query_down))
  end

  @spec find_fact_by_key(String.t(), String.t() | nil, String.t()) :: {:ok, Entry.t()} | {:error, :not_found}
  def find_fact_by_key(project_path, run_id, key) do
    project_path
    |> list_entries(run_id)
    |> Enum.find(fn entry -> entry.type == :fact && entry.key == key end)
    |> case do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  @spec promote_run_entries(String.t(), String.t()) :: :ok
  def promote_run_entries(project_path, run_id) do
    run_entries = list_entries(project_path, run_id)

    Enum.each(run_entries, fn entry ->
      promoted = %{entry | scope: :project}

      case entry.type do
        :fact ->
          # Upsert: if a project fact with same key exists, replace it
          case find_fact_by_key(project_path, nil, entry.key) do
            {:ok, existing} ->
              updated = Entry.update(existing, %{value: entry.value, rationale: entry.rationale}, entry.provenance.source)
              save_entry(project_path, nil, updated)

            {:error, :not_found} ->
              save_entry(project_path, nil, promoted)
          end

        :note ->
          save_entry(project_path, nil, promoted)
      end
    end)

    :ok
  end

  defp entries_dir(project_path, nil), do: Path.join([project_path, @blackboard_dir, "entries"])
  defp entries_dir(project_path, run_id), do: Path.join([project_path, @runs_dir, run_id, "blackboard", "entries"])

  defp matches_query?(entry, query) do
    searchable = [
      entry.key,
      entry.value,
      entry.title,
      entry.body,
      entry.rationale,
      if(entry.category, do: Atom.to_string(entry.category))
      | entry.tags
    ]

    searchable
    |> Enum.reject(&is_nil/1)
    |> Enum.any?(fn field -> field |> String.downcase() |> String.contains?(query) end)
  end
end
