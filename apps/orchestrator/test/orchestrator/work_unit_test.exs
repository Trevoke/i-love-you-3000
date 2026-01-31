defmodule Orchestrator.WorkUnitTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkUnit

  describe "new/1" do
    test "creates work unit from required fields" do
      unit = WorkUnit.new(%{
        id: "impl-auth",
        title: "Implement auth",
        type: :implement,
        data: %{prompt: "Build login"}
      })

      assert unit.id == "impl-auth"
      assert unit.title == "Implement auth"
      assert unit.type == :implement
      assert unit.status == :pending
      assert unit.parent == nil
      assert unit.blocked_by == []
      assert unit.data == %{prompt: "Build login"}
      assert unit.assigned_to == nil
      assert unit.output == nil
      assert unit.error == nil
    end

    test "creates work unit with parent and blocked_by" do
      unit = WorkUnit.new(%{
        id: "test-auth",
        title: "Test auth",
        type: :test,
        parent: "root",
        blocked_by: ["impl-auth"],
        data: %{}
      })

      assert unit.parent == "root"
      assert unit.blocked_by == ["impl-auth"]
    end
  end

  describe "ready?/2" do
    test "ready when pending and all blocked_by units are completed" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, blocked_by: ["u0"], data: %{}})
      units = %{"u0" => %WorkUnit{id: "u0", status: :completed, type: :implement, blocked_by: [], data: %{}}}

      assert WorkUnit.ready?(unit, units)
    end

    test "not ready when blocked_by unit is still pending" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, blocked_by: ["u0"], data: %{}})
      units = %{"u0" => %WorkUnit{id: "u0", status: :pending, type: :implement, blocked_by: [], data: %{}}}

      refute WorkUnit.ready?(unit, units)
    end

    test "not ready when status is not pending" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, blocked_by: [], data: %{}}
      refute WorkUnit.ready?(unit, %{})
    end

    test "ready when no blocked_by and pending" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, data: %{}})
      assert WorkUnit.ready?(unit, %{})
    end
  end

  describe "start/2" do
    test "transitions from pending to running with container" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, data: %{}})
      started = WorkUnit.start(unit, "container-abc")

      assert started.status == :running
      assert started.assigned_to == "container-abc"
      assert started.started_at != nil
    end

    test "raises if not pending" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}

      assert_raise ArgumentError, fn ->
        WorkUnit.start(unit, "container-abc")
      end
    end
  end

  describe "complete/2" do
    test "marks running unit as completed with output" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}
      completed = WorkUnit.complete(unit, %{result: "done"})

      assert completed.status == :completed
      assert completed.output == %{result: "done"}
      assert completed.completed_at != nil
    end
  end

  describe "fail/2" do
    test "marks running unit as failed with error" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}
      failed = WorkUnit.fail(unit, "Agent crashed")

      assert failed.status == :failed
      assert failed.error == "Agent crashed"
    end
  end

  describe "reset_for_retry/1" do
    test "resets failed unit to pending" do
      unit = %WorkUnit{id: "u1", status: :failed, type: :implement, data: %{}, error: "crash"}
      reset = WorkUnit.reset_for_retry(unit)

      assert reset.status == :pending
      assert reset.error == nil
      assert reset.assigned_to == nil
    end
  end

  describe "parent_complete?/2" do
    test "parent is complete when all children have terminal status" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}},
        "child-1" => %WorkUnit{id: "child-1", status: :completed, type: :implement, parent: "root", data: %{}},
        "child-2" => %WorkUnit{id: "child-2", status: :completed, type: :implement, parent: "root", data: %{}}
      }

      assert WorkUnit.parent_complete?("root", units)
    end

    test "parent is not complete when a child is still running" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}},
        "child-1" => %WorkUnit{id: "child-1", status: :completed, type: :implement, parent: "root", data: %{}},
        "child-2" => %WorkUnit{id: "child-2", status: :running, type: :implement, parent: "root", data: %{}}
      }

      refute WorkUnit.parent_complete?("root", units)
    end

    test "parent with no children is not complete" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}}
      }

      refute WorkUnit.parent_complete?("root", units)
    end
  end

  describe "children/2" do
    test "returns all direct children of a parent" do
      units = %{
        "root" => %WorkUnit{id: "root", parent: nil, status: :pending, type: :implement, data: %{}},
        "a" => %WorkUnit{id: "a", parent: "root", status: :pending, type: :implement, data: %{}},
        "b" => %WorkUnit{id: "b", parent: "root", status: :pending, type: :implement, data: %{}},
        "c" => %WorkUnit{id: "c", parent: "a", status: :pending, type: :implement, data: %{}}
      }

      children = WorkUnit.children("root", units)
      ids = Enum.map(children, & &1.id) |> Enum.sort()

      assert ids == ["a", "b"]
    end
  end

  describe "skip/1" do
    test "marks a pending unit as skipped" do
      unit = WorkUnit.new(%{id: "u1", type: :implement, data: %{}})
      skipped = WorkUnit.skip(unit)
      assert skipped.status == :skipped
    end
  end

  describe "ready?/2 with skipped dependencies" do
    test "treats skipped deps as satisfied" do
      dep = %{WorkUnit.new(%{id: "dep", type: :implement, data: %{}}) | status: :skipped}
      unit = WorkUnit.new(%{id: "u1", type: :implement, data: %{}, blocked_by: ["dep"]})
      units = %{"dep" => dep, "u1" => unit}
      assert WorkUnit.ready?(unit, units)
    end
  end

  describe "parent_complete?/2 with skipped children" do
    test "treats skipped children as terminal" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}},
        "child-1" => %WorkUnit{id: "child-1", status: :completed, type: :implement, parent: "root", data: %{}},
        "child-2" => %WorkUnit{id: "child-2", status: :skipped, type: :implement, parent: "root", data: %{}}
      }

      assert WorkUnit.parent_complete?("root", units)
    end
  end

  describe "serialization" do
    test "to_map/1 and from_map/1 round-trip" do
      unit = WorkUnit.new(%{
        id: "u1",
        title: "Test",
        type: :implement,
        parent: "root",
        blocked_by: ["u0"],
        data: %{prompt: "hello"}
      })

      map = WorkUnit.to_map(unit)
      restored = WorkUnit.from_map(map)

      assert restored.id == unit.id
      assert restored.title == unit.title
      assert restored.type == unit.type
      assert restored.parent == unit.parent
      assert restored.blocked_by == unit.blocked_by
      assert restored.status == unit.status
    end

    test "round-trips skipped status" do
      unit = %{WorkUnit.new(%{id: "u1", type: :implement, data: %{}}) | status: :skipped}
      map = WorkUnit.to_map(unit)
      assert map["status"] == "skipped"
      restored = WorkUnit.from_map(map)
      assert restored.status == :skipped
    end
  end
end
