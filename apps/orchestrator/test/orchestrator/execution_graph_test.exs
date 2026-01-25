defmodule Orchestrator.ExecutionGraphTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Node
  alias Orchestrator.ExecutionGraph.Edge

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

  describe "Edge struct" do
    test "creates edge with required fields" do
      edge = %Edge{
        from: "exec-abc123",
        to: "exec-def456",
        fan_out: false
      }

      assert edge.from == "exec-abc123"
      assert edge.to == "exec-def456"
      assert edge.fan_out == false
    end

    test "fan_out defaults to false" do
      edge = %Edge{from: "a", to: "b"}
      assert edge.fan_out == false
    end
  end

  describe "ExecutionGraph struct" do
    test "new/1 creates empty graph with id and template_source" do
      graph = ExecutionGraph.new(template_source: "dag.json")

      assert graph.id =~ ~r/^run-[a-f0-9]+$/
      assert graph.template_source == "dag.json"
      assert graph.nodes == %{}
      assert graph.edges == []
      assert graph.root_node == nil
    end
  end
end
