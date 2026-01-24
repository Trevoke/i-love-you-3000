defmodule Orchestrator.BeadsCoordinatorTest do
  use ExUnit.Case, async: false

  alias Orchestrator.BeadsCoordinator
  alias Orchestrator.Bead

  describe "compute_workers_to_spawn/3" do
    test "returns count of workers needed for ready beads" do
      beads = [
        %Bead{id: "1", status: :pending, blocked_by: []},
        %Bead{id: "2", status: :pending, blocked_by: []},
        %Bead{id: "3", status: :in_progress, blocked_by: []}
      ]

      current_workers = []
      max_workers = 5

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      # 2 ready beads (pending with no blockers), no current workers
      assert count == 2
    end

    test "respects max_workers limit" do
      beads =
        Enum.map(1..10, fn i ->
          %Bead{id: "#{i}", status: :pending, blocked_by: []}
        end)

      current_workers = []
      max_workers = 3

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      assert count == 3
    end

    test "accounts for existing workers" do
      beads = [
        %Bead{id: "1", status: :pending, blocked_by: []},
        %Bead{id: "2", status: :pending, blocked_by: []}
      ]

      current_workers = [%{id: "w1", status: :running}]
      max_workers = 5

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      # 2 ready - 1 existing = 1 needed
      assert count == 1
    end

    test "excludes beads with blockers" do
      beads = [
        %Bead{id: "1", status: :pending, blocked_by: []},
        %Bead{id: "2", status: :pending, blocked_by: ["1"]}
      ]

      current_workers = []
      max_workers = 5

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      # Only bead 1 is ready
      assert count == 1
    end
  end
end
