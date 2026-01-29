defmodule Orchestrator.EventsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Events

  describe "work unit events" do
    test "work_unit_started/3 creates proper event tuple" do
      event = Events.work_unit_started("run-1", "unit-1", "container-abc")

      assert event == {:work_unit_started, "run-1", "unit-1", "container-abc"}
    end

    test "work_unit_completed/2 creates proper event tuple" do
      event = Events.work_unit_completed("run-1", "unit-1")

      assert event == {:work_unit_completed, "run-1", "unit-1"}
    end

    test "work_unit_failed/3 creates proper event tuple" do
      event = Events.work_unit_failed("run-1", "unit-1", "missing_tool: curl")

      assert event == {:work_unit_failed, "run-1", "unit-1", "missing_tool: curl"}
    end

    test "grouping_complete/2 creates proper event tuple" do
      event = Events.grouping_complete("run-1", "parent-1")

      assert event == {:grouping_complete, "run-1", "parent-1"}
    end

    test "units_added/2 creates proper event tuple" do
      event = Events.units_added("run-1", ["u1", "u2"])

      assert event == {:units_added, "run-1", ["u1", "u2"]}
    end

    test "run_complete/2 creates proper event tuple" do
      stats = %{total: 5, completed: 4, failed: 1, pending: 0, running: 0}
      event = Events.run_complete("run-1", stats)

      assert event == {:run_complete, "run-1", stats}
    end
  end
end
