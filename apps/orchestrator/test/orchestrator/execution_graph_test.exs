defmodule Orchestrator.ExecutionGraphTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Node
  alias Orchestrator.ExecutionGraph.Edge
  alias Orchestrator.DAG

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

  describe "from_template/1" do
    test "creates execution graph from DAG template" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "write-plan", name: "Write Plan", agent_config: "planner"},
          %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}
        ],
        edges: [
          %DAG.Edge{from: "write-plan", to: "create-beads"},
          %DAG.Edge{from: "create-beads", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

      # Should have 2 nodes
      assert map_size(graph.nodes) == 2

      # All nodes should be pending
      assert Enum.all?(graph.nodes, fn {_id, node} -> node.status == :pending end)

      # All nodes should have UUIDs
      assert Enum.all?(graph.nodes, fn {id, node} -> id == node.id end)
      assert Enum.all?(graph.nodes, fn {id, _node} -> id =~ ~r/^exec-/ end)

      # Should preserve node_type from template
      node_types = graph.nodes |> Map.values() |> Enum.map(& &1.node_type) |> Enum.sort()
      assert node_types == ["create-beads", "write-plan"]

      # Should have edges connecting the execution nodes
      assert length(graph.edges) == 2

      # Should have a root node
      assert graph.root_node != nil
      root = graph.nodes[graph.root_node]
      assert root.node_type == "write-plan"
    end

    test "preserves fan_out on edges" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"},
          %DAG.Node{id: "worker", name: "Worker", agent_config: "worker"}
        ],
        edges: [
          %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
          %DAG.Edge{from: "worker", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

      fan_out_edge = Enum.find(graph.edges, & &1.fan_out)
      assert fan_out_edge != nil
    end
  end

  describe "get_node/2" do
    test "returns node by id" do
      node = %Node{id: "exec-123", node_type: "test", status: :pending}
      graph = %ExecutionGraph{nodes: %{"exec-123" => node}}

      assert ExecutionGraph.get_node(graph, "exec-123") == node
    end

    test "returns nil for unknown id" do
      graph = %ExecutionGraph{nodes: %{}}
      assert ExecutionGraph.get_node(graph, "unknown") == nil
    end
  end

  describe "put_node/2" do
    test "adds or updates node in graph" do
      graph = %ExecutionGraph{nodes: %{}}
      node = %Node{id: "exec-456", node_type: "test", status: :pending}

      updated = ExecutionGraph.put_node(graph, node)

      assert updated.nodes["exec-456"] == node
    end
  end

  describe "mark_running/3" do
    test "updates node to running with container_id and timestamp" do
      node = %Node{id: "exec-123", node_type: "test", status: :pending}
      graph = %ExecutionGraph{nodes: %{"exec-123" => node}}

      updated = ExecutionGraph.mark_running(graph, "exec-123", "agent-xyz")

      running_node = updated.nodes["exec-123"]
      assert running_node.status == :running
      assert running_node.container_id == "agent-xyz"
      assert running_node.started_at != nil
    end
  end

  describe "mark_completed/3" do
    test "updates node to completed with output and timestamp" do
      node = %Node{id: "exec-123", node_type: "test", status: :running, started_at: DateTime.utc_now()}
      graph = %ExecutionGraph{nodes: %{"exec-123" => node}}
      output = %{"beads" => ["bd-001", "bd-002"]}

      updated = ExecutionGraph.mark_completed(graph, "exec-123", output)

      completed_node = updated.nodes["exec-123"]
      assert completed_node.status == :completed
      assert completed_node.output == output
      assert completed_node.completed_at != nil
    end
  end

  describe "mark_failed/3" do
    test "updates node to failed with error and timestamp" do
      node = %Node{id: "exec-123", node_type: "test", status: :running, started_at: DateTime.utc_now()}
      graph = %ExecutionGraph{nodes: %{"exec-123" => node}}
      error = {:missing_tool, "bd", "needs CLI"}

      updated = ExecutionGraph.mark_failed(graph, "exec-123", error)

      failed_node = updated.nodes["exec-123"]
      assert failed_node.status == :failed
      assert failed_node.error == error
      assert failed_node.completed_at != nil
    end
  end

  describe "next_runnable/1" do
    test "returns root node when all nodes are pending" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
          %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: "step-2"},
          %DAG.Edge{from: "step-2", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      runnable = ExecutionGraph.next_runnable(graph)

      assert length(runnable) == 1
      [node] = runnable
      assert node.node_type == "step-1"
      assert node.status == :pending
    end

    test "returns next pending node after predecessor completes" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
          %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: "step-2"},
          %DAG.Edge{from: "step-2", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)

      # Find and complete step-1
      step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

      runnable = ExecutionGraph.next_runnable(graph)

      assert length(runnable) == 1
      [node] = runnable
      assert node.node_type == "step-2"
    end

    test "returns empty list when all nodes completed" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "step-1", to: nil}]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> hd()
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

      assert ExecutionGraph.next_runnable(graph) == []
    end

    test "returns empty list when current node is running" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
          %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: "step-2"},
          %DAG.Edge{from: "step-2", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

      # step-2 can't run yet (step-1 still running)
      runnable = ExecutionGraph.next_runnable(graph)
      assert runnable == []
    end

    test "returns empty list for empty graph" do
      graph = ExecutionGraph.new()
      assert ExecutionGraph.next_runnable(graph) == []
    end
  end
end
