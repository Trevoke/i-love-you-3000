defmodule Orchestrator.WorkTree.Persistence do
  @moduledoc """
  Persists work unit trees to disk.

  Storage: .i-love-you-3000/runs/<run-id>/work_tree.json
  """

  alias Orchestrator.WorkUnit

  @runs_dir ".i-love-you-3000/runs"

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
end
