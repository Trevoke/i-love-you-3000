defmodule Orchestrator.WorkUnit do
  @moduledoc """
  Represents a unit of work in the execution pipeline.

  Work units form a tree via `parent` and a DAG via `blocked_by`.
  A parent is a grouping only (never executed). A unit is ready when
  it is pending and all its `blocked_by` units are completed.
  """

  @type status :: :pending | :running | :completed | :failed | :skipped
  @type work_type :: :research | :implement | :test | :review | :merge | :assess | :complete | atom()

  @type t :: %__MODULE__{
    id: String.t(),
    title: String.t() | nil,
    type: work_type(),
    parent: String.t() | nil,
    blocked_by: [String.t()],
    data: map(),
    status: status(),
    assigned_to: String.t() | nil,
    output: map() | nil,
    error: String.t() | nil,
    started_at: DateTime.t() | nil,
    completed_at: DateTime.t() | nil
  }

  @enforce_keys [:id, :type, :data]
  defstruct [
    :id,
    :title,
    :type,
    :parent,
    :assigned_to,
    :output,
    :error,
    :started_at,
    :completed_at,
    blocked_by: [],
    data: %{},
    status: :pending
  ]

  @doc "Creates a new work unit from a map of attributes."
  @spec new(map()) :: t()
  def new(attrs) do
    %__MODULE__{
      id: Map.fetch!(attrs, :id),
      title: Map.get(attrs, :title),
      type: Map.fetch!(attrs, :type),
      parent: Map.get(attrs, :parent),
      blocked_by: Map.get(attrs, :blocked_by, []),
      data: Map.get(attrs, :data, %{}),
      status: :pending
    }
  end

  @doc "Returns true if the unit is ready to execute."
  @spec ready?(t(), %{String.t() => t()}) :: boolean()
  def ready?(%__MODULE__{status: :pending, blocked_by: blocked_by}, all_units) do
    Enum.all?(blocked_by, fn dep_id ->
      case Map.get(all_units, dep_id) do
        %__MODULE__{status: status} when status in [:completed, :skipped] -> true
        _ -> false
      end
    end)
  end

  def ready?(%__MODULE__{}, _all_units), do: false

  @doc "Starts the unit with a container."
  @spec start(t(), String.t()) :: t()
  def start(%__MODULE__{status: :pending} = unit, container_id) do
    %{unit | status: :running, assigned_to: container_id, started_at: DateTime.utc_now()}
  end

  def start(%__MODULE__{}, _container_id) do
    raise ArgumentError, "can only start a pending work unit"
  end

  @doc "Marks unit as completed with output."
  @spec complete(t(), map()) :: t()
  def complete(%__MODULE__{status: :running} = unit, output) do
    %{unit | status: :completed, output: output, completed_at: DateTime.utc_now()}
  end

  @doc "Marks unit as failed with error."
  @spec fail(t(), String.t()) :: t()
  def fail(%__MODULE__{status: :running} = unit, error) do
    %{unit | status: :failed, error: error}
  end

  @doc "Marks a pending unit as skipped (bypassed during chain restart)."
  @spec skip(t()) :: t()
  def skip(%__MODULE__{status: :pending} = unit) do
    %{unit | status: :skipped}
  end

  @doc "Resets failed unit for retry."
  @spec reset_for_retry(t()) :: t()
  def reset_for_retry(%__MODULE__{status: :failed} = unit) do
    %{unit | status: :pending, error: nil, assigned_to: nil}
  end

  @doc "Returns true if all children of the given parent have terminal status."
  @spec parent_complete?(String.t(), %{String.t() => t()}) :: boolean()
  def parent_complete?(parent_id, all_units) do
    kids = children(parent_id, all_units)

    length(kids) > 0 and
      Enum.all?(kids, fn child -> child.status in [:completed, :failed, :skipped] end)
  end

  @doc "Returns direct children of a parent."
  @spec children(String.t(), %{String.t() => t()}) :: [t()]
  def children(parent_id, all_units) do
    all_units
    |> Map.values()
    |> Enum.filter(fn unit -> unit.parent == parent_id end)
  end

  @doc "Serializes to map for persistence."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = unit) do
    %{
      "id" => unit.id,
      "title" => unit.title,
      "type" => Atom.to_string(unit.type),
      "parent" => unit.parent,
      "blocked_by" => unit.blocked_by,
      "data" => stringify_keys(unit.data),
      "status" => Atom.to_string(unit.status),
      "assigned_to" => unit.assigned_to,
      "output" => unit.output,
      "error" => unit.error,
      "started_at" => datetime_to_string(unit.started_at),
      "completed_at" => datetime_to_string(unit.completed_at)
    }
  end

  @doc "Deserializes from map."
  @spec from_map(map()) :: t()
  def from_map(map) do
    %__MODULE__{
      id: map["id"],
      title: map["title"],
      type: parse_type(map["type"]),
      parent: map["parent"],
      blocked_by: map["blocked_by"] || [],
      data: map["data"] || %{},
      status: parse_status(map["status"]),
      assigned_to: map["assigned_to"],
      output: map["output"],
      error: map["error"],
      started_at: string_to_datetime(map["started_at"]),
      completed_at: string_to_datetime(map["completed_at"])
    }
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp parse_type("research"), do: :research
  defp parse_type("implement"), do: :implement
  defp parse_type("test"), do: :test
  defp parse_type("review"), do: :review
  defp parse_type("merge"), do: :merge
  defp parse_type("assess"), do: :assess
  defp parse_type("complete"), do: :complete
  defp parse_type("image_rebuild"), do: :image_rebuild
  defp parse_type(other), do: String.to_atom(other)

  defp parse_status("pending"), do: :pending
  defp parse_status("running"), do: :running
  defp parse_status("completed"), do: :completed
  defp parse_status("failed"), do: :failed
  defp parse_status("skipped"), do: :skipped

  defp datetime_to_string(nil), do: nil
  defp datetime_to_string(dt), do: DateTime.to_iso8601(dt)

  defp string_to_datetime(nil), do: nil
  defp string_to_datetime(s) do
    {:ok, dt, _offset} = DateTime.from_iso8601(s)
    dt
  end
end
