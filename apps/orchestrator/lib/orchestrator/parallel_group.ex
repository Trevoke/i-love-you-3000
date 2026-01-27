defmodule Orchestrator.ParallelGroup do
  @moduledoc """
  Manages a parallel group - a marked subgraph that processes work units concurrently.

  Units flow through group nodes independently (assembly-line model).
  """

  alias Orchestrator.WorkUnit

  @type status :: :pending | :running | :completed | :partial_failure | :failed

  @type t :: %__MODULE__{
    id: String.t(),
    entry_node: String.t(),
    exit_node: String.t(),
    max_concurrency: pos_integer(),
    work_units: %{String.t() => WorkUnit.t()}
  }

  @enforce_keys [:id, :entry_node, :exit_node, :max_concurrency]
  defstruct [
    :id,
    :entry_node,
    :exit_node,
    :max_concurrency,
    work_units: %{}
  ]

  @doc "Creates a new parallel group"
  @spec new(String.t(), String.t(), String.t(), pos_integer()) :: t()
  def new(id, entry_node, exit_node, max_concurrency) do
    %__MODULE__{
      id: id,
      entry_node: entry_node,
      exit_node: exit_node,
      max_concurrency: max_concurrency
    }
  end

  @doc "Adds work units from producer output"
  @spec add_units(t(), [%{id: String.t(), data: map()}]) :: t()
  def add_units(%__MODULE__{} = group, items) do
    units =
      items
      |> Enum.map(fn %{id: id, data: data} ->
        {id, WorkUnit.new(id, data, group.entry_node)}
      end)
      |> Map.new()

    %{group | work_units: Map.merge(group.work_units, units)}
  end

  @doc "Returns pending units that can be started (up to available capacity)"
  @spec next_runnable(t()) :: [WorkUnit.t()]
  def next_runnable(%__MODULE__{} = group) do
    running_count = count_running(group)
    available = max(0, group.max_concurrency - running_count)

    group.work_units
    |> Map.values()
    |> Enum.filter(&(&1.status == :pending))
    |> Enum.take(available)
  end

  @doc "Starts a unit with container"
  @spec start_unit(t(), String.t(), String.t()) :: t()
  def start_unit(%__MODULE__{} = group, unit_id, container_id) do
    update_unit(group, unit_id, &WorkUnit.start(&1, container_id))
  end

  @doc "Advances unit to next node"
  @spec advance_unit(t(), String.t(), String.t()) :: t()
  def advance_unit(%__MODULE__{} = group, unit_id, next_node) do
    update_unit(group, unit_id, &WorkUnit.advance(&1, next_node))
  end

  @doc "Completes a unit (exited the group)"
  @spec complete_unit(t(), String.t()) :: t()
  def complete_unit(%__MODULE__{} = group, unit_id) do
    update_unit(group, unit_id, &WorkUnit.complete/1)
  end

  @doc "Fails a unit"
  @spec fail_unit(t(), String.t(), String.t()) :: t()
  def fail_unit(%__MODULE__{} = group, unit_id, error) do
    update_unit(group, unit_id, &WorkUnit.fail(&1, error))
  end

  @doc "Retries a failed unit"
  @spec retry_unit(t(), String.t()) :: t()
  def retry_unit(%__MODULE__{} = group, unit_id) do
    update_unit(group, unit_id, &WorkUnit.reset_for_retry/1)
  end

  @doc "Returns overall group status"
  @spec status(t()) :: status()
  def status(%__MODULE__{work_units: units}) when map_size(units) == 0, do: :pending

  def status(%__MODULE__{} = group) do
    stats = stats(group)

    cond do
      stats.running > 0 -> :running
      stats.pending == stats.total -> :pending
      stats.pending > 0 -> :running
      stats.failed > 0 and stats.completed > 0 -> :partial_failure
      stats.failed > 0 -> :failed
      stats.completed == stats.total -> :completed
      true -> :pending
    end
  end

  @doc "Returns counts by status"
  @spec stats(t()) :: %{total: integer(), pending: integer(), running: integer(), completed: integer(), failed: integer()}
  def stats(%__MODULE__{work_units: units}) do
    initial = %{total: 0, pending: 0, running: 0, completed: 0, failed: 0}

    Enum.reduce(units, initial, fn {_id, unit}, acc ->
      acc
      |> Map.update!(:total, &(&1 + 1))
      |> Map.update!(unit.status, &(&1 + 1))
    end)
  end

  @doc "Finds unit by container_id"
  @spec find_unit_by_container(t(), String.t()) :: WorkUnit.t() | nil
  def find_unit_by_container(%__MODULE__{work_units: units}, container_id) do
    units
    |> Map.values()
    |> Enum.find(&(&1.container_id == container_id))
  end

  @doc "Returns units at a specific node"
  @spec units_at_node(t(), String.t()) :: [WorkUnit.t()]
  def units_at_node(%__MODULE__{work_units: units}, node_id) do
    units
    |> Map.values()
    |> Enum.filter(&(&1.current_node == node_id))
  end

  # Private helpers

  defp count_running(%__MODULE__{work_units: units}) do
    units
    |> Map.values()
    |> Enum.count(&(&1.status == :running))
  end

  defp update_unit(%__MODULE__{} = group, unit_id, fun) do
    case Map.get(group.work_units, unit_id) do
      nil -> group
      unit -> %{group | work_units: Map.put(group.work_units, unit_id, fun.(unit))}
    end
  end

  @doc "Serializes to map for persistence"
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = group) do
    %{
      "id" => group.id,
      "entry_node" => group.entry_node,
      "exit_node" => group.exit_node,
      "max_concurrency" => group.max_concurrency,
      "work_units" => group.work_units
      |> Enum.map(fn {id, unit} -> {id, WorkUnit.to_map(unit)} end)
      |> Map.new()
    }
  end

  @doc "Deserializes from map"
  @spec from_map(map()) :: t()
  def from_map(map) do
    work_units =
      (map["work_units"] || %{})
      |> Enum.map(fn {id, unit_map} -> {id, WorkUnit.from_map(unit_map)} end)
      |> Map.new()

    %__MODULE__{
      id: map["id"],
      entry_node: map["entry_node"],
      exit_node: map["exit_node"],
      max_concurrency: map["max_concurrency"],
      work_units: work_units
    }
  end
end
