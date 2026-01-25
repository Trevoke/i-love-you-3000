defmodule Orchestrator.ExecutionGraphTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph.Node

  describe "Node struct" do
    test "creates node with required fields" do
      node = %Node{
        id: "exec-abc123",
        node_type: "write-plan",
        agent_config: "planner",
        status: :pending
      }

      assert node.id == "exec-abc123"
      assert node.node_type == "write-plan"
      assert node.agent_config == "planner"
      assert node.status == :pending
      assert node.container_id == nil
      assert node.started_at == nil
      assert node.completed_at == nil
      assert node.output == nil
      assert node.error == nil
    end
  end
end
