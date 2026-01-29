defmodule Orchestrator.BeadTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Bead
  alias Orchestrator.WorkUnit

  describe "from_json/1" do
    test "parses a bead from JSON map" do
      json = %{
        "id" => "bd-a1b2",
        "title" => "Implement auth",
        "status" => "pending",
        "blocked_by" => ["bd-c3d4"],
        "parent" => "bd-epic-1"
      }

      assert {:ok, bead} = Bead.from_json(json)
      assert bead.id == "bd-a1b2"
      assert bead.title == "Implement auth"
      assert bead.status == :pending
      assert bead.blocked_by == ["bd-c3d4"]
      assert bead.parent == "bd-epic-1"
    end

    test "handles in_progress status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "in_progress"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.status == :in_progress
    end

    test "handles completed status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "completed"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.status == :completed
    end

    test "handles failed status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "failed"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.status == :failed
    end

    test "returns error for invalid status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "invalid"}
      assert {:error, _} = Bead.from_json(json)
    end

    test "parses type field from JSON" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "pending", "type" => "research"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.type == :research
    end

    test "defaults type to :implement when absent" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "pending"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.type == :implement
    end

    test "parses data field from JSON" do
      json = %{
        "id" => "bd-x",
        "title" => "Test",
        "status" => "pending",
        "data" => %{"description" => "Some work"}
      }

      assert {:ok, bead} = Bead.from_json(json)
      assert bead.data == %{"description" => "Some work"}
    end

    test "defaults data to empty map when absent" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "pending"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.data == %{}
    end

    test "parses output field from JSON" do
      json = %{
        "id" => "bd-x",
        "title" => "Test",
        "status" => "completed",
        "output" => %{"result" => "success"}
      }

      assert {:ok, bead} = Bead.from_json(json)
      assert bead.output == %{"result" => "success"}
    end

    test "parses error field from JSON" do
      json = %{
        "id" => "bd-x",
        "title" => "Test",
        "status" => "failed",
        "error" => "something went wrong"
      }

      assert {:ok, bead} = Bead.from_json(json)
      assert bead.error == "something went wrong"
    end
  end

  describe "ready?/1" do
    test "returns true when pending with no blockers" do
      bead = %Bead{id: "bd-1", status: :pending, blocked_by: []}
      assert Bead.ready?(bead)
    end

    test "returns false when pending with blockers" do
      bead = %Bead{id: "bd-1", status: :pending, blocked_by: ["bd-2"]}
      refute Bead.ready?(bead)
    end

    test "returns false when in_progress" do
      bead = %Bead{id: "bd-1", status: :in_progress, blocked_by: []}
      refute Bead.ready?(bead)
    end

    test "returns false when completed" do
      bead = %Bead{id: "bd-1", status: :completed, blocked_by: []}
      refute Bead.ready?(bead)
    end

    test "returns false when failed" do
      bead = %Bead{id: "bd-1", status: :failed, blocked_by: []}
      refute Bead.ready?(bead)
    end
  end

  describe "to_work_unit/1" do
    test "converts a pending bead to a pending work unit" do
      bead = %Bead{
        id: "bd-1",
        title: "Do something",
        status: :pending,
        type: :implement,
        data: %{"desc" => "work"},
        blocked_by: ["bd-0"],
        assigned_to: nil,
        parent: "bd-epic"
      }

      wu = Bead.to_work_unit(bead)

      assert %WorkUnit{} = wu
      assert wu.id == "bd-1"
      assert wu.title == "Do something"
      assert wu.status == :pending
      assert wu.type == :implement
      assert wu.data == %{"desc" => "work"}
      assert wu.blocked_by == ["bd-0"]
      assert wu.parent == "bd-epic"
      assert wu.assigned_to == nil
    end

    test "maps in_progress to running" do
      bead = %Bead{id: "bd-2", title: "Active", status: :in_progress, type: :test}
      wu = Bead.to_work_unit(bead)
      assert wu.status == :running
    end

    test "preserves completed status" do
      bead = %Bead{
        id: "bd-3",
        title: "Done",
        status: :completed,
        type: :review,
        output: %{"result" => "ok"}
      }

      wu = Bead.to_work_unit(bead)
      assert wu.status == :completed
      assert wu.output == %{"result" => "ok"}
    end

    test "preserves failed status" do
      bead = %Bead{
        id: "bd-4",
        title: "Broken",
        status: :failed,
        type: :implement,
        error: "timeout"
      }

      wu = Bead.to_work_unit(bead)
      assert wu.status == :failed
      assert wu.error == "timeout"
    end
  end

  describe "from_work_unit/1" do
    test "converts a pending work unit to a pending bead" do
      wu = %WorkUnit{
        id: "bd-1",
        title: "Do something",
        status: :pending,
        type: :implement,
        data: %{"desc" => "work"},
        blocked_by: ["bd-0"],
        assigned_to: nil,
        parent: "bd-epic"
      }

      bead = Bead.from_work_unit(wu)

      assert %Bead{} = bead
      assert bead.id == "bd-1"
      assert bead.title == "Do something"
      assert bead.status == :pending
      assert bead.type == :implement
      assert bead.data == %{"desc" => "work"}
      assert bead.blocked_by == ["bd-0"]
      assert bead.parent == "bd-epic"
      assert bead.assigned_to == nil
    end

    test "maps running to in_progress" do
      wu = %WorkUnit{id: "bd-2", type: :test, data: %{}, status: :running}
      bead = Bead.from_work_unit(wu)
      assert bead.status == :in_progress
    end

    test "preserves completed status" do
      wu = %WorkUnit{
        id: "bd-3",
        type: :review,
        data: %{},
        status: :completed,
        output: %{"result" => "ok"}
      }

      bead = Bead.from_work_unit(wu)
      assert bead.status == :completed
      assert bead.output == %{"result" => "ok"}
    end

    test "preserves failed status" do
      wu = %WorkUnit{
        id: "bd-4",
        type: :implement,
        data: %{},
        status: :failed,
        error: "timeout"
      }

      bead = Bead.from_work_unit(wu)
      assert bead.status == :failed
      assert bead.error == "timeout"
    end
  end

  describe "round-trip conversion" do
    test "bead |> to_work_unit |> from_work_unit preserves data" do
      bead = %Bead{
        id: "bd-rt",
        title: "Round trip",
        status: :pending,
        type: :research,
        data: %{"key" => "value"},
        blocked_by: ["bd-dep"],
        assigned_to: "worker-1",
        parent: "bd-epic",
        output: nil,
        error: nil
      }

      round_tripped = bead |> Bead.to_work_unit() |> Bead.from_work_unit()

      assert round_tripped.id == bead.id
      assert round_tripped.title == bead.title
      assert round_tripped.status == bead.status
      assert round_tripped.type == bead.type
      assert round_tripped.data == bead.data
      assert round_tripped.blocked_by == bead.blocked_by
      assert round_tripped.assigned_to == bead.assigned_to
      assert round_tripped.parent == bead.parent
      assert round_tripped.output == bead.output
      assert round_tripped.error == bead.error
    end

    test "in_progress round-trips correctly through running" do
      bead = %Bead{
        id: "bd-ip",
        title: "In progress task",
        status: :in_progress,
        type: :implement,
        assigned_to: "worker-2"
      }

      round_tripped = bead |> Bead.to_work_unit() |> Bead.from_work_unit()

      assert round_tripped.status == :in_progress
      assert round_tripped.assigned_to == "worker-2"
    end
  end
end
