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

  describe "commit_sha" do
    test "new/1 accepts commit_sha option" do
      graph = ExecutionGraph.new(commit_sha: "abc123def456")
      assert graph.commit_sha == "abc123def456"
    end

    test "from_template/2 accepts commit_sha option" do
      dag = %Orchestrator.DAG{nodes: [], edges: []}
      graph = ExecutionGraph.from_template(dag, commit_sha: "abc123def456")
      assert graph.commit_sha == "abc123def456"
    end
  end

  describe "started_at" do
    test "new/1 sets started_at to current time" do
      before = DateTime.utc_now()
      graph = ExecutionGraph.new()
      after_time = DateTime.utc_now()

      assert graph.started_at != nil
      assert DateTime.compare(graph.started_at, before) in [:gt, :eq]
      assert DateTime.compare(graph.started_at, after_time) in [:lt, :eq]
    end

    test "from_template/2 sets started_at to current time" do
      dag = %Orchestrator.DAG{nodes: [], edges: []}
      before = DateTime.utc_now()
      graph = ExecutionGraph.from_template(dag)
      after_time = DateTime.utc_now()

      assert graph.started_at != nil
      assert DateTime.compare(graph.started_at, before) in [:gt, :eq]
      assert DateTime.compare(graph.started_at, after_time) in [:lt, :eq]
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

  describe "add_recovery_path/3" do
    test "inserts image-builder and retry node after failed node" do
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

      graph = ExecutionGraph.from_template(dag)

      # Find and fail create-beads
      failed_node = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "create-beads")
      graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})

      # Add recovery path
      graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

      # Should have 4 nodes now (original 2 + image-builder + retry)
      assert map_size(graph.nodes) == 4

      # Should have image-builder node
      image_builder = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "image-builder")
      assert image_builder != nil
      assert image_builder.status == :pending

      # Should have retry node (create-beads again)
      retry_node = graph.nodes
        |> Map.values()
        |> Enum.filter(& &1.node_type == "create-beads")
        |> Enum.find(& &1.status == :pending)
      assert retry_node != nil
      assert retry_node.id != failed_node.id

      # Edge from failed -> image-builder should exist
      edge_to_builder = Enum.find(graph.edges, fn e ->
        e.from == failed_node.id and e.to == image_builder.id
      end)
      assert edge_to_builder != nil

      # Edge from image-builder -> retry should exist
      edge_to_retry = Enum.find(graph.edges, fn e ->
        e.from == image_builder.id and e.to == retry_node.id
      end)
      assert edge_to_retry != nil

      # Edge from retry -> worker should exist (with fan_out preserved)
      worker_node = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "worker")
      edge_to_worker = Enum.find(graph.edges, fn e ->
        e.from == retry_node.id and e.to == worker_node.id
      end)
      assert edge_to_worker != nil
      assert edge_to_worker.fan_out == true
    end

    test "retry node inherits parallel_group and produces_work from failed node" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create-beads", name: "Create Beads", produces_work: true},
          %DAG.Node{id: "worker", name: "Worker", parallel_group: "bead-processing"}
        ],
        edges: [
          %DAG.Edge{from: "create-beads", to: "worker"},
          %DAG.Edge{from: "worker", to: nil}
        ],
        parallel_groups: %{
          "bead-processing" => %DAG.ParallelGroupConfig{
            entry_node: "worker",
            exit_node: "worker",
            max_concurrency: 3
          }
        }
      }

      graph = ExecutionGraph.from_template(dag)

      # Find and fail the worker node (which has parallel_group)
      worker_node = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "worker")
      graph = ExecutionGraph.mark_running(graph, worker_node.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, worker_node.id, {:missing_tool, "bd", "needs CLI"})

      # Add recovery path
      graph = ExecutionGraph.add_recovery_path(graph, worker_node.id, :missing_tool)

      # Find the retry node
      retry_node = graph.nodes
        |> Map.values()
        |> Enum.filter(& &1.node_type == "worker")
        |> Enum.find(& &1.status == :pending)

      assert retry_node != nil
      assert retry_node.parallel_group == "bead-processing"
      assert retry_node.produces_work == false  # worker doesn't produce work

      # Now test a produces_work node
      create_beads = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "create-beads")
      graph = ExecutionGraph.mark_running(graph, create_beads.id, "agent-2")
      graph = ExecutionGraph.mark_failed(graph, create_beads.id, {:missing_tool, "bd", "needs CLI"})
      graph = ExecutionGraph.add_recovery_path(graph, create_beads.id, :missing_tool)

      # Find the retry node for create-beads
      retry_create = graph.nodes
        |> Map.values()
        |> Enum.filter(& &1.node_type == "create-beads")
        |> Enum.find(& &1.status == :pending)

      assert retry_create != nil
      assert retry_create.produces_work == true
    end

    test "next_runnable returns image-builder after adding recovery path" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}],
        edges: [%DAG.Edge{from: "create-beads", to: nil}]
      }

      graph = ExecutionGraph.from_template(dag)
      failed_node = graph.nodes |> Map.values() |> hd()
      graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})
      graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

      runnable = ExecutionGraph.next_runnable(graph)

      assert length(runnable) == 1
      [node] = runnable
      assert node.node_type == "image-builder"
    end

    test "handles consecutive failures (retry also fails)" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}],
        edges: [%DAG.Edge{from: "create-beads", to: nil}]
      }

      graph = ExecutionGraph.from_template(dag)

      # First failure
      failed_node = graph.nodes |> Map.values() |> hd()
      graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})
      graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

      # Complete image-builder
      image_builder = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "image-builder")
      graph = ExecutionGraph.mark_running(graph, image_builder.id, "agent-2")
      graph = ExecutionGraph.mark_completed(graph, image_builder.id, %{})

      # Retry node also fails (different missing tool)
      retry_node = graph.nodes
        |> Map.values()
        |> Enum.filter(& &1.node_type == "create-beads")
        |> Enum.find(& &1.status == :pending)
      graph = ExecutionGraph.mark_running(graph, retry_node.id, "agent-3")
      graph = ExecutionGraph.mark_failed(graph, retry_node.id, {:missing_tool, "curl", "HTTP requests"})

      # Add second recovery path
      graph = ExecutionGraph.add_recovery_path(graph, retry_node.id, :missing_tool)

      # Should now have 5 nodes total: original + 2x(image-builder + retry)
      assert map_size(graph.nodes) == 5

      # Next runnable should be new image-builder
      runnable = ExecutionGraph.next_runnable(graph)
      assert length(runnable) == 1
      [next] = runnable
      assert next.node_type == "image-builder"
      assert next.id != image_builder.id
    end

    test "does NOT add recovery path when failed node is image-builder (prevents infinite loop)" do
      # This tests the fix for the runaway recovery loop bug.
      # When image-builder itself fails (e.g., docker daemon not running),
      # we should NOT spawn another image-builder to "fix" it.

      graph = ExecutionGraph.new(template_source: "test")

      # Manually add an image-builder node that has failed
      image_builder = %Node{
        id: "exec-image-builder-1",
        node_type: "image-builder",
        agent_config: "image-builder",
        status: :failed,
        error: {:missing_tool, "docker", "daemon not running"}
      }

      graph = %{graph | nodes: Map.put(graph.nodes, image_builder.id, image_builder)}

      # Try to add recovery path
      node_count_before = map_size(graph.nodes)
      new_graph = ExecutionGraph.add_recovery_path(graph, image_builder.id, :missing_tool)

      # Graph should be unchanged - no new nodes added
      assert map_size(new_graph.nodes) == node_count_before
      assert new_graph == graph
    end
  end

  describe "parallel groups in execution graph" do
    test "from_template/2 carries over parallel_groups from DAG" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create", agent_config: "create", produces_work: true},
          %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
        ],
        edges: [%DAG.Edge{from: "create", to: "worker"}],
        parallel_groups: %{
          "pg1" => %DAG.ParallelGroupConfig{
            max_concurrency: 3,
            entry_node: "worker",
            exit_node: "worker"
          }
        }
      }

      graph = ExecutionGraph.from_template(dag)

      assert map_size(graph.parallel_groups) == 1
      assert graph.parallel_groups["pg1"].max_concurrency == 3
    end

    test "nodes preserve produces_work and parallel_group fields" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create", agent_config: "create", produces_work: true},
          %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
        ],
        edges: [],
        parallel_groups: %{}
      }

      graph = ExecutionGraph.from_template(dag)
      nodes = Map.values(graph.nodes)

      create_node = Enum.find(nodes, &(&1.node_type == "create"))
      worker_node = Enum.find(nodes, &(&1.node_type == "worker"))

      assert create_node.produces_work == true
      assert worker_node.parallel_group == "pg1"
    end

    test "activate_parallel_group/3 creates work units from producer output" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create", agent_config: "create", produces_work: true},
          %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
        ],
        edges: [%DAG.Edge{from: "create", to: "worker"}],
        parallel_groups: %{
          "pg1" => %DAG.ParallelGroupConfig{
            max_concurrency: 2,
            entry_node: "worker",
            exit_node: "worker"
          }
        }
      }

      graph = ExecutionGraph.from_template(dag)

      items = [
        %{id: "bead-1", data: %{path: "a.md"}},
        %{id: "bead-2", data: %{path: "b.md"}}
      ]

      updated = ExecutionGraph.activate_parallel_group(graph, "pg1", items)

      assert updated.parallel_groups["pg1"].work_units["bead-1"].status == :pending
      assert updated.parallel_groups["pg1"].work_units["bead-2"].current_node == "worker"
    end
  end

  describe "status/1" do
    test "returns :pending when all nodes pending" do
      graph = %ExecutionGraph{
        nodes: %{
          "a" => %Node{id: "a", status: :pending},
          "b" => %Node{id: "b", status: :pending}
        }
      }
      assert ExecutionGraph.status(graph) == :pending
    end

    test "returns :running when any node running" do
      graph = %ExecutionGraph{
        nodes: %{
          "a" => %Node{id: "a", status: :completed},
          "b" => %Node{id: "b", status: :running}
        }
      }
      assert ExecutionGraph.status(graph) == :running
    end

    test "returns :completed when all nodes completed" do
      graph = %ExecutionGraph{
        nodes: %{
          "a" => %Node{id: "a", status: :completed},
          "b" => %Node{id: "b", status: :completed}
        }
      }
      assert ExecutionGraph.status(graph) == :completed
    end

    test "returns :failed when any node failed and none running" do
      graph = %ExecutionGraph{
        nodes: %{
          "a" => %Node{id: "a", status: :completed},
          "b" => %Node{id: "b", status: :failed}
        }
      }
      assert ExecutionGraph.status(graph) == :failed
    end

    test "returns :rebuilding when has failed node AND pending nodes (recovery in progress)" do
      # This represents a recovery scenario: node failed, recovery nodes are pending
      graph = %ExecutionGraph{
        nodes: %{
          "a" => %Node{id: "a", status: :completed},
          "b" => %Node{id: "b", status: :failed},  # Original node failed
          "c" => %Node{id: "c", status: :pending}, # image-builder recovery node
          "d" => %Node{id: "d", status: :pending}  # retry recovery node
        }
      }
      # Should be :rebuilding (recovery in progress), not :failed or :pending
      assert ExecutionGraph.status(graph) == :rebuilding
    end
  end
end
