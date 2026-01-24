defmodule Orchestrator.PipelineRuns do
  @moduledoc """
  Manages pipeline run persistence in .i-love-you-3000/pipeline-runs.json
  """

  @runs_file "pipeline-runs.json"

  defmodule Run do
    @type t :: %__MODULE__{
            id: String.t(),
            design_doc: String.t(),
            started_at: DateTime.t(),
            status: :running | :paused | :completed | :failed | :rebuilding,
            current_node: String.t() | nil,
            completed_nodes: [String.t()],
            max_workers: non_neg_integer()
          }

    defstruct [
      :id,
      :design_doc,
      :started_at,
      :current_node,
      status: :running,
      completed_nodes: [],
      max_workers: 3
    ]
  end

  @doc """
  Creates a new pipeline run.
  """
  @spec create(String.t(), String.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def create(project_path, design_doc, opts) do
    run = %Run{
      id: "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}",
      design_doc: design_doc,
      started_at: DateTime.utc_now(),
      status: :running,
      max_workers: Keyword.get(opts, :max_workers, 3)
    }

    runs = load_runs(project_path)
    runs = [run | runs]
    :ok = save_runs(project_path, runs)

    {:ok, run}
  end

  @doc """
  Gets a pipeline run by ID.
  """
  @spec get(String.t(), String.t()) :: {:ok, Run.t()} | {:error, :not_found}
  def get(project_path, run_id) do
    runs = load_runs(project_path)

    case Enum.find(runs, &(&1.id == run_id)) do
      nil -> {:error, :not_found}
      run -> {:ok, run}
    end
  end

  @doc """
  Updates a pipeline run.
  """
  @spec update(String.t(), String.t(), map()) :: {:ok, Run.t()} | {:error, :not_found}
  def update(project_path, run_id, changes) do
    runs = load_runs(project_path)

    case Enum.find_index(runs, &(&1.id == run_id)) do
      nil ->
        {:error, :not_found}

      index ->
        run = Enum.at(runs, index)
        updated = struct(run, Map.to_list(changes))
        runs = List.replace_at(runs, index, updated)
        :ok = save_runs(project_path, runs)
        {:ok, updated}
    end
  end

  @doc """
  Lists available design docs for pipeline runs.

  Returns all design docs except those with active or completed runs.
  Failed runs are allowed to be retried.
  """
  @spec list_available_designs(String.t()) :: [String.t()]
  def list_available_designs(project_path) do
    plans_dir = Path.join(project_path, "docs/plans")

    # Get design docs with active or completed runs (not failed - those can retry)
    unavailable =
      load_runs(project_path)
      |> Enum.filter(&(&1.status in [:running, :paused, :rebuilding, :completed]))
      |> Enum.map(& &1.design_doc)
      |> MapSet.new()

    case File.ls(plans_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, "-design.md"))
        |> Enum.map(&"docs/plans/#{&1}")
        |> Enum.reject(&MapSet.member?(unavailable, &1))

      {:error, _} ->
        []
    end
  end

  # Private

  defp runs_path(project_path) do
    Path.join([project_path, ".i-love-you-3000", @runs_file])
  end

  defp load_runs(project_path) do
    path = runs_path(project_path)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"runs" => runs}} -> Enum.map(runs, &run_from_map/1)
          _ -> []
        end

      {:error, _} ->
        []
    end
  end

  defp save_runs(project_path, runs) do
    path = runs_path(project_path)
    dir = Path.dirname(path)
    File.mkdir_p!(dir)

    content = Jason.encode!(%{"runs" => Enum.map(runs, &run_to_map/1)}, pretty: true)
    File.write!(path, content)
  end

  defp run_from_map(data) do
    %Run{
      id: data["id"],
      design_doc: data["design_doc"],
      started_at: parse_datetime(data["started_at"]),
      status: String.to_existing_atom(data["status"]),
      current_node: data["current_node"],
      completed_nodes: data["completed_nodes"] || [],
      max_workers: data["max_workers"] || 3
    }
  end

  defp run_to_map(%Run{} = run) do
    %{
      "id" => run.id,
      "design_doc" => run.design_doc,
      "started_at" => DateTime.to_iso8601(run.started_at),
      "status" => Atom.to_string(run.status),
      "current_node" => run.current_node,
      "completed_nodes" => run.completed_nodes,
      "max_workers" => run.max_workers
    }
  end

  defp parse_datetime(nil), do: nil

  defp parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end
end
