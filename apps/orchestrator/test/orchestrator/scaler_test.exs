defmodule Orchestrator.ScalerTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Scaler
  alias Orchestrator.Bead
  alias Orchestrator.Container

  describe "compute_needed_workers/3" do
    test "returns count of workers needed" do
      ready_beads = [
        %Bead{id: "bd-1", status: :pending, blocked_by: []},
        %Bead{id: "bd-2", status: :pending, blocked_by: []},
        %Bead{id: "bd-3", status: :pending, blocked_by: []}
      ]

      running_workers = [
        %Container{id: "w-1", type: :worker, status: :running}
      ]

      max_workers = 5

      assert 2 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "respects max_workers limit" do
      ready_beads = for i <- 1..10, do: %Bead{id: "bd-#{i}", status: :pending, blocked_by: []}
      running_workers = []
      max_workers = 3

      assert 3 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "returns 0 when no ready beads" do
      ready_beads = []
      running_workers = []
      max_workers = 5

      assert 0 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "returns 0 when at capacity" do
      ready_beads = [%Bead{id: "bd-1", status: :pending, blocked_by: []}]

      running_workers =
        for i <- 1..5, do: %Container{id: "w-#{i}", type: :worker, status: :running}

      max_workers = 5

      assert 0 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "excludes non-worker containers from count" do
      ready_beads = [
        %Bead{id: "bd-1", status: :pending, blocked_by: []},
        %Bead{id: "bd-2", status: :pending, blocked_by: []}
      ]

      containers = [
        %Container{id: "w-1", type: :worker, status: :running},
        %Container{id: "lead-1", type: :lead, status: :running}
      ]

      max_workers = 5

      # Lead doesn't count toward worker limit
      assert 1 == Scaler.compute_needed_workers(ready_beads, containers, max_workers)
    end

    test "excludes non-running workers from count" do
      ready_beads = [
        %Bead{id: "bd-1", status: :pending, blocked_by: []},
        %Bead{id: "bd-2", status: :pending, blocked_by: []}
      ]

      containers = [
        %Container{id: "w-1", type: :worker, status: :running},
        %Container{id: "w-2", type: :worker, status: :idle},
        %Container{id: "w-3", type: :worker, status: :pending},
        %Container{id: "w-4", type: :worker, status: :terminated}
      ]

      max_workers = 5

      # Only the running worker counts
      assert 1 == Scaler.compute_needed_workers(ready_beads, containers, max_workers)
    end
  end
end
