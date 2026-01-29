defmodule Orchestrator.WorkOutput do
  @moduledoc """
  Output produced by a completed work unit.
  """

  @type t :: %__MODULE__{
          work_unit_id: String.t(),
          status: :success | :failure,
          result: map() | nil,
          error: String.t() | nil,
          started_at: DateTime.t() | nil,
          completed_at: DateTime.t() | nil,
          container_id: String.t() | nil
        }

  defstruct [
    :work_unit_id,
    :status,
    :result,
    :error,
    :started_at,
    :completed_at,
    :container_id
  ]

  @spec new(map()) :: t()
  def new(attrs) do
    %__MODULE__{
      work_unit_id: Map.fetch!(attrs, :work_unit_id),
      status: Map.fetch!(attrs, :status),
      result: Map.get(attrs, :result),
      error: Map.get(attrs, :error),
      started_at: Map.get(attrs, :started_at),
      completed_at: Map.get(attrs, :completed_at),
      container_id: Map.get(attrs, :container_id)
    }
  end

  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = o) do
    %{
      "work_unit_id" => o.work_unit_id,
      "status" => Atom.to_string(o.status),
      "result" => o.result,
      "error" => o.error,
      "started_at" => if(o.started_at, do: DateTime.to_iso8601(o.started_at)),
      "completed_at" => if(o.completed_at, do: DateTime.to_iso8601(o.completed_at)),
      "container_id" => o.container_id
    }
  end

  @spec from_map(map()) :: t()
  def from_map(map) do
    %__MODULE__{
      work_unit_id: map["work_unit_id"],
      status: String.to_existing_atom(map["status"]),
      result: map["result"],
      error: map["error"],
      started_at: parse_dt(map["started_at"]),
      completed_at: parse_dt(map["completed_at"]),
      container_id: map["container_id"]
    }
  end

  defp parse_dt(nil), do: nil

  defp parse_dt(s) do
    {:ok, dt, _} = DateTime.from_iso8601(s)
    dt
  end
end
