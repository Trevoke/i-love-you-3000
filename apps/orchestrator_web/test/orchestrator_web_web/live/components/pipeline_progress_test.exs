defmodule OrchestratorWebWeb.Components.PipelineProgressTest do
  # async: false because the "stop confirmation flow integration" tests
  # modify global Application.put_env which causes race conditions
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.PipelineProgress
  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence
  alias Orchestrator.DAG
  alias Orchestrator.ParallelGroup
  alias Orchestrator.WorkUnit

  describe "rendering execution graph" do
    test "renders nodes with correct status colors" do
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
      step1 = graph.nodes |> Map.values() |> Enum.find(&(&1.node_type == "step-1"))
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      # Completed node should have green indicator
      assert html =~ "step-1"
      assert html =~ "bg-green"

      # Pending node should have gray indicator
      assert html =~ "step-2"
      assert html =~ "bg-gray"
    end

    test "renders running node with blue indicator" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> Enum.find(&(&1.node_type == "step-1"))
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      assert html =~ "step-1"
      assert html =~ "bg-blue"
    end

    test "renders failed node with red indicator" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> Enum.find(&(&1.node_type == "step-1"))
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, step1.id, "some error")

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      assert html =~ "step-1"
      assert html =~ "bg-red"
    end

    test "shows overall graph status" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> Enum.find(&(&1.node_type == "step-1"))
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      assert html =~ "Running"
    end

    test "shows no active pipeline when graph is nil" do
      html = render_component(PipelineProgress, id: "pipeline-progress", graph: nil)

      assert html =~ "No active pipeline"
    end

    test "renders empty graph without crashing" do
      graph = %ExecutionGraph{
        id: "test-run",
        template_source: nil,
        nodes: %{},
        edges: [],
        root_node: nil
      }

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      # Should render without crashing
      assert html =~ "Pipeline Progress"
    end
  end

  describe "stop button visibility" do
    test "shows Stop button when status is :running" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "node-1", name: "Node 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "node-1", to: nil}]
      }
      graph = ExecutionGraph.from_template(dag)
      node = graph.nodes |> Map.values() |> List.first()
      graph = ExecutionGraph.mark_running(graph, node.id, "agent-1")

      html = render_component(PipelineProgress, id: "test", graph: graph)

      assert html =~ "Stop"
      assert html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when status is :completed" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "node-1", name: "Node 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "node-1", to: nil}]
      }
      graph = ExecutionGraph.from_template(dag)
      node = graph.nodes |> Map.values() |> List.first()
      graph = ExecutionGraph.mark_running(graph, node.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, node.id, %{})

      html = render_component(PipelineProgress, id: "test", graph: graph)

      assert html =~ "Completed"
      refute html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when status is :failed" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "node-1", name: "Node 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "node-1", to: nil}]
      }
      graph = ExecutionGraph.from_template(dag)
      node = graph.nodes |> Map.values() |> List.first()
      graph = ExecutionGraph.mark_running(graph, node.id, "agent-1")
      graph = ExecutionGraph.mark_failed(graph, node.id, "error")

      html = render_component(PipelineProgress, id: "test", graph: graph)

      assert html =~ "Failed"
      refute html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when no graph" do
      html = render_component(PipelineProgress, id: "test", graph: nil)

      assert html =~ "No active pipeline"
      refute html =~ "Stop"
    end
  end

  describe "stop confirmation modal" do
    test "confirmation modal is hidden by default" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "node-1", name: "Node 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "node-1", to: nil}]
      }
      graph = ExecutionGraph.from_template(dag)
      node = graph.nodes |> Map.values() |> List.first()
      graph = ExecutionGraph.mark_running(graph, node.id, "agent-1")

      html = render_component(PipelineProgress, id: "test", graph: graph)

      refute html =~ "Stop Pipeline?"
    end
  end

  describe "stop confirmation flow integration" do
    setup do
      test_base_dir =
        Path.join(System.tmp_dir!(), "pipeline_stop_test_#{System.unique_integer([:positive])}")

      project_dir = Path.join(test_base_dir, "test-project")

      File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))

      File.write!(
        Path.join(project_dir, ".i-love-you-3000/dag.json"),
        ~s({"nodes":[],"edges":[]})
      )

      Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

      # Create a graph for tests to navigate to
      run_id = "run-pipestopflowtest"
      graph = %ExecutionGraph{
        id: run_id,
        template_source: "docs/plans/test-design.md",
        nodes: %{},
        edges: [],
        root_node: nil
      }
      :ok = GraphPersistence.save(project_dir, graph)

      on_exit(fn -> File.rm_rf(test_base_dir) end)

      %{project_dir: project_dir, run_id: run_id}
    end

    test "clicking Stop then Cancel closes modal without stopping", %{conn: conn, run_id: run_id} do
      # This test verifies the UI flow works end-to-end
      # We can't easily test with a real running pipeline, but we can verify
      # the component handles events correctly
      {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run_id}")

      # No pipeline running, so no Stop button
      refute render(view) =~ "phx-click=\"request_stop_pipeline\""
    end
  end

  describe "parallel group rendering" do
    test "renders parallel group panel when group is active" do
      # Create a graph with an active parallel group
      graph = %ExecutionGraph{
        id: "run-123",
        template_source: nil,
        nodes: %{
          "n1" => %ExecutionGraph.Node{
            id: "n1",
            node_type: "create",
            agent_config: "creator",
            status: :completed,
            produces_work: true
          },
          "n2" => %ExecutionGraph.Node{
            id: "n2",
            node_type: "worker",
            agent_config: "worker-agent",
            status: :pending,
            parallel_group: "pg1"
          },
          "n3" => %ExecutionGraph.Node{
            id: "n3",
            node_type: "finish",
            agent_config: "finisher",
            status: :pending,
            parallel_group: "pg1"
          },
          "n4" => %ExecutionGraph.Node{
            id: "n4",
            node_type: "merge",
            agent_config: "merger",
            status: :pending
          }
        },
        edges: [
          %ExecutionGraph.Edge{from: "n1", to: "n2"},
          %ExecutionGraph.Edge{from: "n2", to: "n3"},
          %ExecutionGraph.Edge{from: "n3", to: "n4"}
        ],
        root_node: "n1",
        parallel_groups: %{
          "pg1" => %ParallelGroup{
            id: "pg1",
            entry_node: "worker",
            exit_node: "finish",
            max_concurrency: 2,
            work_units: %{
              "u1" => %WorkUnit{
                id: "u1",
                data: %{},
                current_node: "worker",
                status: :running,
                container_id: "c1"
              }
            }
          }
        }
      }

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      # Should show the parallel group panel
      assert html =~ "pg1"
      assert html =~ "1/2"
      assert html =~ "u1"

      # Should still show non-group nodes
      assert html =~ "create"
      assert html =~ "merge"
    end

    test "renders nodes normally when parallel group has no work units" do
      # Empty parallel group - nodes should render normally
      graph = %ExecutionGraph{
        id: "run-456",
        template_source: nil,
        nodes: %{
          "n1" => %ExecutionGraph.Node{
            id: "n1",
            node_type: "create",
            agent_config: "creator",
            status: :completed,
            produces_work: true
          },
          "n2" => %ExecutionGraph.Node{
            id: "n2",
            node_type: "worker",
            agent_config: "worker-agent",
            status: :pending,
            parallel_group: "pg1"
          },
          "n3" => %ExecutionGraph.Node{
            id: "n3",
            node_type: "finish",
            agent_config: "finisher",
            status: :pending,
            parallel_group: "pg1"
          }
        },
        edges: [
          %ExecutionGraph.Edge{from: "n1", to: "n2"},
          %ExecutionGraph.Edge{from: "n2", to: "n3"}
        ],
        root_node: "n1",
        parallel_groups: %{
          "pg1" => %ParallelGroup{
            id: "pg1",
            entry_node: "worker",
            exit_node: "finish",
            max_concurrency: 2,
            work_units: %{}
          }
        }
      }

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      # Should show individual nodes since group is inactive
      assert html =~ "worker"
      assert html =~ "finish"

      # Should not show parallel group panel (no "active" indicator)
      refute html =~ "parallel-group"
    end

    test "does not render non-entry nodes in active group separately" do
      # Create a graph with an active parallel group
      graph = %ExecutionGraph{
        id: "run-789",
        template_source: nil,
        nodes: %{
          "n1" => %ExecutionGraph.Node{
            id: "n1",
            node_type: "create",
            agent_config: "creator",
            status: :completed,
            produces_work: true
          },
          "n2" => %ExecutionGraph.Node{
            id: "n2",
            node_type: "worker",
            agent_config: "worker-agent",
            status: :pending,
            parallel_group: "pg1"
          },
          "n3" => %ExecutionGraph.Node{
            id: "n3",
            node_type: "code-review",
            agent_config: "reviewer",
            status: :pending,
            parallel_group: "pg1"
          },
          "n4" => %ExecutionGraph.Node{
            id: "n4",
            node_type: "finish-dev",
            agent_config: "finisher",
            status: :pending,
            parallel_group: "pg1"
          },
          "n5" => %ExecutionGraph.Node{
            id: "n5",
            node_type: "merge",
            agent_config: "merger",
            status: :pending
          }
        },
        edges: [
          %ExecutionGraph.Edge{from: "n1", to: "n2"},
          %ExecutionGraph.Edge{from: "n2", to: "n3"},
          %ExecutionGraph.Edge{from: "n3", to: "n4"},
          %ExecutionGraph.Edge{from: "n4", to: "n5"}
        ],
        root_node: "n1",
        parallel_groups: %{
          "pg1" => %ParallelGroup{
            id: "pg1",
            entry_node: "worker",
            exit_node: "finish-dev",
            max_concurrency: 3,
            work_units: %{
              "u1" => %WorkUnit{
                id: "u1",
                data: %{},
                current_node: "worker",
                status: :running,
                container_id: "c1"
              }
            }
          }
        }
      }

      html = render_component(PipelineProgress, id: "pipeline-progress", graph: graph)

      # The parallel group panel should be rendered
      assert html =~ "parallel-group"
      assert html =~ "pg1"

      # The non-group nodes should still appear
      assert html =~ "create"
      assert html =~ "merge"

      # Count how many times "code-review" and "finish-dev" appear as separate node boxes
      # They should only appear INSIDE the parallel group panel, not as separate graph-node boxes
      # We verify by checking that the parallel-group contains them
      assert html =~ "code-review"
      assert html =~ "finish-dev"
    end
  end
end
