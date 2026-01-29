defmodule Orchestrator.Bead do
  @moduledoc """
  Represents a bead (task) from the beads tracking system.

  Bead is the persistence format (what's stored on disk in `.beads/` JSONL files).
  Use `to_work_unit/1` and `from_work_unit/1` to convert between Bead and the
  runtime `Orchestrator.WorkUnit` format used by PipelineExecutor.
  """

  alias Orchestrator.WorkUnit

  @type status :: :pending | :in_progress | :completed | :failed

  @type t :: %__MODULE__{
          id: String.t(),
          title: String.t(),
          status: status(),
          type: WorkUnit.work_type(),
          blocked_by: [String.t()],
          assigned_to: String.t() | nil,
          parent: String.t() | nil,
          project_id: String.t() | nil,
          data: map(),
          output: map() | nil,
          error: String.t() | nil
        }

  defstruct [
    :id,
    :title,
    :status,
    :parent,
    :project_id,
    :output,
    :error,
    type: :implement,
    blocked_by: [],
    assigned_to: nil,
    data: %{}
  ]

  @status_map %{
    "pending" => :pending,
    "in_progress" => :in_progress,
    "completed" => :completed,
    "failed" => :failed
  }

  @doc """
  Parses a bead from a JSON map.
  """
  @spec from_json(map()) :: {:ok, t()} | {:error, String.t()}
  def from_json(json) do
    with {:ok, status} <- parse_status(json["status"]) do
      {:ok,
       %__MODULE__{
         id: json["id"],
         title: json["title"],
         status: status,
         type: parse_type(json["type"]),
         blocked_by: json["blocked_by"] || [],
         assigned_to: json["assigned_to"],
         parent: json["parent"],
         project_id: json["project_id"],
         data: json["data"] || %{},
         output: json["output"],
         error: json["error"]
       }}
    end
  end

  @doc """
  Converts a Bead to a WorkUnit for runtime use.

  Maps bead status `in_progress` to WorkUnit status `running`.
  All other statuses are preserved as-is.
  """
  @spec to_work_unit(t()) :: WorkUnit.t()
  def to_work_unit(%__MODULE__{} = bead) do
    %WorkUnit{
      id: bead.id,
      title: bead.title,
      type: bead.type,
      parent: bead.parent,
      blocked_by: bead.blocked_by,
      data: bead.data,
      status: bead_status_to_work_unit(bead.status),
      assigned_to: bead.assigned_to,
      output: bead.output,
      error: bead.error
    }
  end

  @doc """
  Converts a WorkUnit back to a Bead for persistence.

  Maps WorkUnit status `running` to bead status `in_progress`.
  All other statuses are preserved as-is.
  """
  @spec from_work_unit(WorkUnit.t()) :: t()
  def from_work_unit(%WorkUnit{} = wu) do
    %__MODULE__{
      id: wu.id,
      title: wu.title,
      type: wu.type,
      parent: wu.parent,
      blocked_by: wu.blocked_by,
      data: wu.data,
      status: work_unit_status_to_bead(wu.status),
      assigned_to: wu.assigned_to,
      output: wu.output,
      error: wu.error
    }
  end

  defp parse_status(status) when is_binary(status) do
    case Map.fetch(@status_map, status) do
      {:ok, s} -> {:ok, s}
      :error -> {:error, "invalid status: #{status}"}
    end
  end

  defp parse_status(nil), do: {:ok, :pending}

  defp parse_type(nil), do: :implement
  defp parse_type(type) when is_binary(type), do: String.to_existing_atom(type)

  defp bead_status_to_work_unit(:in_progress), do: :running
  defp bead_status_to_work_unit(status), do: status

  defp work_unit_status_to_bead(:running), do: :in_progress
  defp work_unit_status_to_bead(status), do: status

  @doc """
  Returns true if the bead is ready to be worked on.
  A bead is ready if it's pending and has no blockers.
  """
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{status: :pending, blocked_by: []}), do: true
  def ready?(%__MODULE__{}), do: false
end
