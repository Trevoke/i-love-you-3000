defmodule Orchestrator.Bead do
  @moduledoc """
  Represents a bead (task) from the beads tracking system.
  """

  @type status :: :pending | :in_progress | :completed

  @type t :: %__MODULE__{
          id: String.t(),
          title: String.t(),
          status: status(),
          blocked_by: [String.t()],
          assigned_to: String.t() | nil,
          parent: String.t() | nil,
          project_id: String.t() | nil
        }

  defstruct [
    :id,
    :title,
    :status,
    :parent,
    :project_id,
    blocked_by: [],
    assigned_to: nil
  ]

  @status_map %{
    "pending" => :pending,
    "in_progress" => :in_progress,
    "completed" => :completed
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
         blocked_by: json["blocked_by"] || [],
         assigned_to: json["assigned_to"],
         parent: json["parent"],
         project_id: json["project_id"]
       }}
    end
  end

  defp parse_status(status) when is_binary(status) do
    case Map.fetch(@status_map, status) do
      {:ok, s} -> {:ok, s}
      :error -> {:error, "invalid status: #{status}"}
    end
  end

  defp parse_status(nil), do: {:ok, :pending}

  @doc """
  Returns true if the bead is ready to be worked on.
  A bead is ready if it's pending and has no blockers.
  """
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{status: :pending, blocked_by: []}), do: true
  def ready?(%__MODULE__{}), do: false
end
