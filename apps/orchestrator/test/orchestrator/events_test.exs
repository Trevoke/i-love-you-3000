# apps/orchestrator/test/orchestrator/events_test.exs
defmodule Orchestrator.EventsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Events

  describe "work unit events" do
    test "work_unit_started/5 creates proper event tuple" do
      event = Events.work_unit_started("run-1", "pg1", "unit-1", "worker", "container-abc")

      assert event == {:work_unit_started, "run-1", "pg1", "unit-1", "worker", "container-abc"}
    end

    test "work_unit_advanced/5 creates proper event tuple" do
      event = Events.work_unit_advanced("run-1", "pg1", "unit-1", "worker", "code-review")

      assert event == {:work_unit_advanced, "run-1", "pg1", "unit-1", "worker", "code-review"}
    end

    test "work_unit_finished/4 creates proper event tuple" do
      event = Events.work_unit_finished("run-1", "pg1", "unit-1", :completed)

      assert event == {:work_unit_finished, "run-1", "pg1", "unit-1", :completed}
    end

    test "parallel_group_finished/3 creates proper event tuple" do
      stats = %{total: 5, completed: 4, failed: 1}
      event = Events.parallel_group_finished("run-1", "pg1", stats)

      assert event == {:parallel_group_finished, "run-1", "pg1", stats}
    end
  end
end
