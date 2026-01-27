# apps/orchestrator/test/orchestrator/parallel_group_test.exs
defmodule Orchestrator.ParallelGroupTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ParallelGroup

  describe "new/4" do
    test "creates parallel group with config and empty units" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)

      assert group.id == "bead-processing"
      assert group.entry_node == "worker"
      assert group.exit_node == "finish-dev"
      assert group.max_concurrency == 3
      assert group.work_units == %{}
    end
  end

  describe "add_units/2" do
    test "creates work units from items at entry node" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)
      items = [
        %{id: "unit-1", data: %{path: "a.md"}},
        %{id: "unit-2", data: %{path: "b.md"}}
      ]

      updated = ParallelGroup.add_units(group, items)

      assert map_size(updated.work_units) == 2
      assert updated.work_units["unit-1"].current_node == "worker"
      assert updated.work_units["unit-2"].data == %{path: "b.md"}
    end
  end

  describe "next_runnable/1" do
    test "returns pending units up to available capacity" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])

      runnable = ParallelGroup.next_runnable(group)

      assert length(runnable) == 2
      assert Enum.all?(runnable, &(&1.status == :pending))
    end

    test "respects max_concurrency with running units" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])

      # Start one unit
      updated = ParallelGroup.start_unit(group, "u1", "container-1")

      runnable = ParallelGroup.next_runnable(updated)

      # Only 1 slot available (2 max - 1 running)
      assert length(runnable) == 1
    end

    test "returns empty when at capacity" do
      group = ParallelGroup.new("g", "worker", "finish", 1)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      assert ParallelGroup.next_runnable(group) == []
    end
  end

  describe "start_unit/3" do
    test "marks unit as running with container" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

      updated = ParallelGroup.start_unit(group, "u1", "container-abc")

      assert updated.work_units["u1"].status == :running
      assert updated.work_units["u1"].container_id == "container-abc"
    end
  end

  describe "advance_unit/3" do
    test "moves unit to next node" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      updated = ParallelGroup.advance_unit(group, "u1", "code-review")

      assert updated.work_units["u1"].current_node == "code-review"
      assert updated.work_units["u1"].status == :pending
    end
  end

  describe "complete_unit/2" do
    test "marks unit as completed when at exit node" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "finish")
      |> ParallelGroup.start_unit("u1", "c2")

      updated = ParallelGroup.complete_unit(group, "u1")

      assert updated.work_units["u1"].status == :completed
    end
  end

  describe "fail_unit/3" do
    test "marks unit as failed" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      updated = ParallelGroup.fail_unit(group, "u1", "timeout")

      assert updated.work_units["u1"].status == :failed
      assert updated.work_units["u1"].error == "timeout"
    end
  end

  describe "retry_unit/2" do
    test "resets failed unit to pending" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.fail_unit("u1", "crash")

      updated = ParallelGroup.retry_unit(group, "u1")

      assert updated.work_units["u1"].status == :pending
      assert updated.work_units["u1"].error == nil
    end
  end

  describe "status/1" do
    test "returns :pending when no units started" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

      assert ParallelGroup.status(group) == :pending
    end

    test "returns :running when any unit running" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      assert ParallelGroup.status(group) == :running
    end

    test "returns :completed when all units completed" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "f")
      |> ParallelGroup.start_unit("u1", "c2")
      |> ParallelGroup.complete_unit("u1")

      assert ParallelGroup.status(group) == :completed
    end

    test "returns :partial_failure when some failed, all done" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")
      |> ParallelGroup.fail_unit("u1", "err")
      |> ParallelGroup.advance_unit("u2", "f")
      |> ParallelGroup.start_unit("u2", "c3")
      |> ParallelGroup.complete_unit("u2")

      assert ParallelGroup.status(group) == :partial_failure
    end
  end

  describe "stats/1" do
    test "returns counts by status" do
      group = ParallelGroup.new("g", "w", "f", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")

      stats = ParallelGroup.stats(group)

      assert stats.total == 3
      assert stats.pending == 1
      assert stats.running == 2
      assert stats.completed == 0
      assert stats.failed == 0
    end
  end

  describe "find_unit_by_container/2" do
    test "returns unit with matching container_id" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "container-abc")

      unit = ParallelGroup.find_unit_by_container(group, "container-abc")

      assert unit.id == "u1"
    end

    test "returns nil when not found" do
      group = ParallelGroup.new("g", "w", "f", 2)

      assert ParallelGroup.find_unit_by_container(group, "nope") == nil
    end
  end

  describe "units_at_node/2" do
    test "returns units currently at given node" do
      group = ParallelGroup.new("g", "worker", "finish", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "code-review")

      at_worker = ParallelGroup.units_at_node(group, "worker")
      at_review = ParallelGroup.units_at_node(group, "code-review")

      assert length(at_worker) == 2
      assert length(at_review) == 1
      assert hd(at_review).id == "u1"
    end
  end

  describe "serialization" do
    test "to_map/1 serializes parallel group" do
      group = ParallelGroup.new("pg1", "worker", "finish", 3)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

      map = ParallelGroup.to_map(group)

      assert map["id"] == "pg1"
      assert map["max_concurrency"] == 3
      assert map_size(map["work_units"]) == 1
    end

    test "from_map/1 deserializes parallel group" do
      map = %{
        "id" => "pg1",
        "entry_node" => "worker",
        "exit_node" => "finish",
        "max_concurrency" => 2,
        "work_units" => %{
          "u1" => %{
            "id" => "u1",
            "data" => %{},
            "current_node" => "worker",
            "status" => "pending"
          }
        }
      }

      group = ParallelGroup.from_map(map)

      assert group.id == "pg1"
      assert group.max_concurrency == 2
      assert group.work_units["u1"].status == :pending
    end
  end
end
