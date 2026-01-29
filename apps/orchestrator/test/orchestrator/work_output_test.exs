defmodule Orchestrator.WorkOutputTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkOutput

  describe "new/1" do
    test "creates work output with required fields" do
      output = WorkOutput.new(%{
        work_unit_id: "impl-auth",
        status: :success,
        result: %{files_changed: 3},
        container_id: "orchestrator-123"
      })

      assert output.work_unit_id == "impl-auth"
      assert output.status == :success
      assert output.result == %{files_changed: 3}
      assert output.container_id == "orchestrator-123"
    end
  end

  describe "serialization" do
    test "to_map/1 and from_map/1 round-trip" do
      output = WorkOutput.new(%{
        work_unit_id: "u1",
        status: :success,
        result: %{done: true},
        container_id: "c1"
      })

      map = WorkOutput.to_map(output)
      restored = WorkOutput.from_map(map)

      assert restored.work_unit_id == output.work_unit_id
      assert restored.status == output.status
    end
  end
end
