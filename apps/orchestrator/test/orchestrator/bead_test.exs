defmodule Orchestrator.BeadTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Bead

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

    test "returns error for invalid status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "invalid"}
      assert {:error, _} = Bead.from_json(json)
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
  end
end
