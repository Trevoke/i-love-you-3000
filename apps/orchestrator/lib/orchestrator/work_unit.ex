defmodule Orchestrator.WorkUnit do
  @moduledoc """
  Represents a unit of work flowing through a parallel group.

  Each unit progresses independently through group nodes (assembly-line model).
  """

  @type status :: :pending | :running | :completed | :failed

  @type t :: %__MODULE__{
    id: String.t(),
    data: map(),
    current_node: String.t(),
    status: status(),
    container_id: String.t() | nil,
    started_at: DateTime.t() | nil,
    completed_at: DateTime.t() | nil,
    error: String.t() | nil
  }

  @enforce_keys [:id, :data, :current_node]
  defstruct [
    :id,
    :data,
    :current_node,
    status: :pending,
    container_id: nil,
    started_at: nil,
    completed_at: nil,
    error: nil
  ]

  @doc "Creates a new work unit at the entry node"
  @spec new(String.t(), map(), String.t()) :: t()
  def new(id, data, entry_node) do
    %__MODULE__{
      id: id,
      data: data,
      current_node: entry_node
    }
  end

  @doc "Starts the unit with a container"
  @spec start(t(), String.t()) :: t()
  def start(%__MODULE__{status: :pending} = unit, container_id) do
    %{unit | status: :running, container_id: container_id, started_at: DateTime.utc_now()}
  end

  def start(%__MODULE__{}, _container_id) do
    raise ArgumentError, "can only start a pending work unit"
  end

  @doc "Advances unit to next node"
  @spec advance(t(), String.t()) :: t()
  def advance(%__MODULE__{} = unit, next_node) do
    %{unit | current_node: next_node, status: :pending, container_id: nil}
  end

  @doc "Marks unit as completed (exited the group)"
  @spec complete(t()) :: t()
  def complete(%__MODULE__{status: :running} = unit) do
    %{unit | status: :completed, completed_at: DateTime.utc_now()}
  end

  @doc "Marks unit as failed with error"
  @spec fail(t(), String.t()) :: t()
  def fail(%__MODULE__{status: :running} = unit, error) do
    %{unit | status: :failed, error: error}
  end

  @doc "Resets failed unit for retry"
  @spec reset_for_retry(t()) :: t()
  def reset_for_retry(%__MODULE__{status: :failed} = unit) do
    %{unit | status: :pending, error: nil, container_id: nil}
  end

  @doc "Serializes to map for persistence"
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = unit) do
    %{
      "id" => unit.id,
      "data" => stringify_keys(unit.data),
      "current_node" => unit.current_node,
      "status" => Atom.to_string(unit.status),
      "container_id" => unit.container_id,
      "started_at" => datetime_to_string(unit.started_at),
      "completed_at" => datetime_to_string(unit.completed_at),
      "error" => unit.error
    }
  end

  @doc "Deserializes from map"
  @spec from_map(map()) :: t()
  def from_map(map) do
    %__MODULE__{
      id: map["id"],
      data: map["data"] || %{},
      current_node: map["current_node"],
      status: parse_status(map["status"]),
      container_id: map["container_id"],
      started_at: string_to_datetime(map["started_at"]),
      completed_at: string_to_datetime(map["completed_at"]),
      error: map["error"]
    }
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp parse_status("pending"), do: :pending
  defp parse_status("running"), do: :running
  defp parse_status("completed"), do: :completed
  defp parse_status("failed"), do: :failed

  defp datetime_to_string(nil), do: nil
  defp datetime_to_string(dt), do: DateTime.to_iso8601(dt)

  defp string_to_datetime(nil), do: nil

  defp string_to_datetime(s) do
    {:ok, dt, _offset} = DateTime.from_iso8601(s)
    dt
  end
end
