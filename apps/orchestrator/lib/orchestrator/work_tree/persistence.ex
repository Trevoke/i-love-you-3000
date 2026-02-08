defmodule Orchestrator.WorkTree.Persistence do
  @moduledoc """
  Persists work unit trees to disk.

  Storage: .ilyk3k/runs/<run-id>/work_tree.json
  """

  alias Orchestrator.WorkUnit

  @runs_dir ".ilyk3k/runs"

  @spec save(String.t(), String.t(), %{String.t() => WorkUnit.t()}) :: :ok
  def save(project_path, run_id, units) do
    run_dir = Path.join([project_path, @runs_dir, run_id])
    File.mkdir_p!(run_dir)

    data = Map.new(units, fn {id, unit} -> {id, WorkUnit.to_map(unit)} end)
    content = Jason.encode!(data, pretty: true)
    File.write!(Path.join(run_dir, "work_tree.json"), content)
    :ok
  end

  @spec load(String.t(), String.t()) ::
          {:ok, %{String.t() => WorkUnit.t()}} | {:error, :not_found | :invalid_json}
  def load(project_path, run_id) do
    path = Path.join([project_path, @runs_dir, run_id, "work_tree.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} ->
            units = Map.new(data, fn {id, map} -> {id, WorkUnit.from_map(map)} end)
            {:ok, units}

          {:error, _} ->
            {:error, :invalid_json}
        end

      {:error, _} ->
        {:error, :not_found}
    end
  end

  @doc "Lists design documents from docs/plans/ ending in -design.md"
  @spec list_available_designs(String.t()) :: [String.t()]
  def list_available_designs(project_path) do
    plans_dir = Path.join(project_path, "docs/plans")

    case File.ls(plans_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, "-design.md"))
        |> Enum.sort()
        |> Enum.map(&Path.join("docs/plans", &1))

      {:error, _} ->
        []
    end
  end

  @doc "Lists all pipeline runs for a project by scanning run directories."
  @spec list_runs(String.t()) :: [map()]
  def list_runs(project_path) do
    runs_dir = Path.join([project_path, @runs_dir])

    case File.ls(runs_dir) do
      {:ok, entries} ->
        entries
        |> Enum.filter(&String.starts_with?(&1, "run-"))
        |> Enum.map(fn run_id ->
          case load(project_path, run_id) do
            {:ok, units} ->
              stats = Orchestrator.WorkTree.stats(units)
              meta = load_run_metadata(project_path, run_id)

              %{
                id: run_id,
                units: units,
                template_source: meta[:template_source],
                commit_sha: meta[:commit_sha],
                started_at: meta[:started_at],
                stats: stats,
                status: compute_run_status(stats)
              }

            {:error, _} ->
              nil
          end
        end)
        |> Enum.reject(&is_nil/1)
        |> Enum.sort_by(& &1.started_at, {:desc, DateTime})

      {:error, _} ->
        []
    end
  end

  @doc "Saves run metadata alongside the work tree."
  @spec save_metadata(String.t(), String.t(), map()) :: :ok
  def save_metadata(project_path, run_id, metadata) do
    run_dir = Path.join([project_path, @runs_dir, run_id])
    File.mkdir_p!(run_dir)
    content = Jason.encode!(metadata, pretty: true)
    File.write!(Path.join(run_dir, "metadata.json"), content)
    :ok
  end

  @doc "Merges new keys into an existing metadata.json (read-modify-write)."
  @spec update_metadata(String.t(), String.t(), map()) :: :ok
  def update_metadata(project_path, run_id, updates) do
    path = Path.join([project_path, @runs_dir, run_id, "metadata.json"])

    existing =
      case File.read(path) do
        {:ok, content} ->
          case Jason.decode(content) do
            {:ok, data} -> data
            _ -> %{}
          end

        _ ->
          %{}
      end

    File.write!(path, Jason.encode!(Map.merge(existing, updates), pretty: true))
    :ok
  end

  defp load_run_metadata(project_path, run_id) do
    path = Path.join([project_path, @runs_dir, run_id, "metadata.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} ->
            %{
              template_source: data["template_source"],
              commit_sha: data["commit_sha"],
              started_at: parse_datetime(data["started_at"])
            }

          {:error, _} ->
            %{}
        end

      {:error, _} ->
        %{}
    end
  end

  defp compute_run_status(stats) do
    cond do
      stats.running > 0 -> :running
      stats.failed > 0 -> :failed
      stats.pending > 0 -> :pending
      stats.completed == stats.total -> :completed
      true -> :pending
    end
  end

  defp parse_datetime(nil), do: nil

  defp parse_datetime(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} -> dt
      {:error, _} -> nil
    end
  end
end
