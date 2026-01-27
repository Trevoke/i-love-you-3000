defmodule Orchestrator.WorkUnitTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkUnit

  describe "new/2" do
    test "creates work unit with pending status at entry node" do
      unit = WorkUnit.new("unit-1", %{path: "beads/bead-1.md"}, "worker")

      assert unit.id == "unit-1"
      assert unit.data == %{path: "beads/bead-1.md"}
      assert unit.current_node == "worker"
      assert unit.status == :pending
      assert unit.container_id == nil
      assert unit.error == nil
    end
  end

  describe "start/2" do
    test "transitions from pending to running with container_id" do
      unit = WorkUnit.new("unit-1", %{}, "worker")
      started = WorkUnit.start(unit, "container-abc")

      assert started.status == :running
      assert started.container_id == "container-abc"
      assert started.started_at != nil
    end

    test "raises if not pending" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running}

      assert_raise ArgumentError, fn ->
        WorkUnit.start(unit, "container-abc")
      end
    end
  end

  describe "advance/2" do
    test "moves unit to next node and resets to pending" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running, container_id: "abc"}
      advanced = WorkUnit.advance(unit, "code-review")

      assert advanced.current_node == "code-review"
      assert advanced.status == :pending
      assert advanced.container_id == nil
    end
  end

  describe "complete/1" do
    test "marks running unit as completed" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "finish-dev") | status: :running}
      completed = WorkUnit.complete(unit)

      assert completed.status == :completed
      assert completed.completed_at != nil
    end
  end

  describe "fail/2" do
    test "marks running unit as failed with error" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running}
      failed = WorkUnit.fail(unit, "Agent crashed")

      assert failed.status == :failed
      assert failed.error == "Agent crashed"
    end
  end

  describe "reset_for_retry/1" do
    test "resets failed unit to pending at current node" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :failed, error: "crash"}
      reset = WorkUnit.reset_for_retry(unit)

      assert reset.status == :pending
      assert reset.error == nil
      assert reset.current_node == "worker"
    end
  end

  describe "serialization" do
    test "to_map/1 serializes work unit" do
      unit = WorkUnit.new("u1", %{path: "a.md"}, "worker")
      |> WorkUnit.start("container-1")

      map = WorkUnit.to_map(unit)

      assert map["id"] == "u1"
      assert map["data"] == %{"path" => "a.md"}
      assert map["current_node"] == "worker"
      assert map["status"] == "running"
      assert map["container_id"] == "container-1"
    end

    test "from_map/1 deserializes work unit" do
      map = %{
        "id" => "u1",
        "data" => %{"path" => "a.md"},
        "current_node" => "worker",
        "status" => "running",
        "container_id" => "c1"
      }

      unit = WorkUnit.from_map(map)

      assert unit.id == "u1"
      assert unit.status == :running
      assert unit.container_id == "c1"
    end
  end
end
