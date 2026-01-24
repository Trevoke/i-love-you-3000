defmodule Orchestrator.Scaler do
  @moduledoc """
  Computes how many worker containers to spawn based on ready beads.

  Formula:
    needed = min(ready_beads - running_workers, max_workers - running_workers)
  """

  alias Orchestrator.Bead
  alias Orchestrator.Container

  @doc """
  Computes how many new workers should be spawned.
  """
  @spec compute_needed_workers([Bead.t()], [Container.t()], non_neg_integer()) ::
          non_neg_integer()
  def compute_needed_workers(ready_beads, containers, max_workers) do
    ready_count = length(ready_beads)

    running_workers =
      containers
      |> Enum.filter(&(&1.type == :worker and &1.status == :running))
      |> length()

    available_slots = max_workers - running_workers
    unassigned_beads = ready_count - running_workers

    max(0, min(unassigned_beads, available_slots))
  end
end
