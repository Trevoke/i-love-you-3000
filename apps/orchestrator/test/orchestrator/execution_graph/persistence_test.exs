defmodule Orchestrator.ExecutionGraph.PersistenceTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence
  alias Orchestrator.DAG

  setup do
    test_dir = Path.join(System.tmp_dir!(), "eg_persist_#{System.unique_integer([:positive])}")
    File.mkdir_p!(test_dir)
    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  describe "save/2 and load/2" do
    test "round-trips execution graph", %{project_path: project_path} do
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

      graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

      # Mark first node as completed
      step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{"result" => "ok"})

      # Save
      :ok = Persistence.save(project_path, graph)

      # Load
      {:ok, loaded} = Persistence.load(project_path, graph.id)

      assert loaded.id == graph.id
      assert loaded.template_source == graph.template_source
      assert map_size(loaded.nodes) == 2
      assert length(loaded.edges) == 2

      # Verify node state was preserved
      loaded_step1 = loaded.nodes[step1.id]
      assert loaded_step1.status == :completed
      assert loaded_step1.output == %{"result" => "ok"}
    end

    test "returns error for unknown run", %{project_path: project_path} do
      assert {:error, :not_found} = Persistence.load(project_path, "run-unknown")
    end

    test "returns error for corrupted JSON", %{project_path: project_path} do
      # Create run directory with corrupted JSON
      run_id = "run-corrupted"
      run_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id])
      File.mkdir_p!(run_dir)
      File.write!(Path.join(run_dir, "graph.json"), "{ invalid json")

      assert {:error, :invalid_json} = Persistence.load(project_path, run_id)
    end
  end

  describe "list_runs/1" do
    test "lists all runs for a project", %{project_path: project_path} do
      dag = %DAG{
        nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "step-1", to: nil}]
      }

      # Create two runs
      graph1 = ExecutionGraph.from_template(dag)
      graph2 = ExecutionGraph.from_template(dag)

      :ok = Persistence.save(project_path, graph1)
      :ok = Persistence.save(project_path, graph2)

      runs = Persistence.list_runs(project_path)

      assert length(runs) == 2
      run_ids = Enum.map(runs, & &1.id)
      assert graph1.id in run_ids
      assert graph2.id in run_ids
    end

    test "returns empty list when no runs exist", %{project_path: project_path} do
      assert Persistence.list_runs(project_path) == []
    end
  end

  describe "get_active/1" do
    test "returns running graph", %{project_path: project_path} do
      dag = %DAG{
        nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "step-1", to: nil}]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> hd()
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

      :ok = Persistence.save(project_path, graph)

      assert {:ok, active} = Persistence.get_active(project_path)
      assert active.id == graph.id
    end

    test "returns :none when no active runs", %{project_path: project_path} do
      dag = %DAG{
        nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
        edges: [%DAG.Edge{from: "step-1", to: nil}]
      }

      # Create and complete a run
      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> hd()
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

      :ok = Persistence.save(project_path, graph)

      assert :none = Persistence.get_active(project_path)
    end
  end

  describe "commit_sha persistence" do
    test "save and load preserves commit_sha", %{project_path: project_path} do
      graph = %ExecutionGraph{
        id: "run-commitsha1234567",
        template_source: "docs/plans/test-design.md",
        commit_sha: "abc123def456789",
        nodes: %{},
        edges: [],
        root_node: nil
      }

      :ok = Persistence.save(project_path, graph)
      {:ok, loaded} = Persistence.load(project_path, graph.id)

      assert loaded.commit_sha == "abc123def456789"
    end
  end

  describe "list_available_designs/1" do
    test "lists design documents from docs/plans", %{project_path: project_path} do
      plans_dir = Path.join(project_path, "docs/plans")
      File.mkdir_p!(plans_dir)

      # Create some design docs
      File.write!(Path.join(plans_dir, "2026-01-01-feature-a-design.md"), "# Feature A")
      File.write!(Path.join(plans_dir, "2026-01-02-feature-b-design.md"), "# Feature B")
      File.write!(Path.join(plans_dir, "2026-01-03-implementation-plan.md"), "# Plan")  # Not a design

      designs = Persistence.list_available_designs(project_path)

      assert length(designs) == 2
      assert "docs/plans/2026-01-01-feature-a-design.md" in designs
      assert "docs/plans/2026-01-02-feature-b-design.md" in designs
    end

    test "returns empty list when no designs exist", %{project_path: project_path} do
      assert Persistence.list_available_designs(project_path) == []
    end
  end
end
