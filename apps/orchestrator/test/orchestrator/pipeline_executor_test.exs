defmodule Orchestrator.PipelineExecutorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineExecutor
  alias Orchestrator.PipelineRuns
  alias Orchestrator.DAG

  setup do
    # Generate unique path at runtime for test isolation
    test_project = Path.join(System.tmp_dir!(), "pipeline_executor_test_#{System.unique_integer([:positive])}")

    # Create project structure
    File.mkdir_p!(Path.join([test_project, ".i-love-you-3000", "agents"]))
    File.mkdir_p!(Path.join(test_project, "docs/plans"))

    # Create a simple DAG
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test-agent"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }
    DAG.save(test_project, dag)

    # Create agent config
    File.write!(
      Path.join([test_project, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create design doc
    File.write!(
      Path.join(test_project, "docs/plans/2026-01-19-test-design.md"),
      "# Test Design\n\nThis is a test."
    )

    on_exit(fn -> File.rm_rf!(test_project) end)
    %{project_path: test_project}
  end

  describe "start_link/1" do
    test "starts pipeline executor and creates run record", %{project_path: project_path} do
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md",
        max_workers: 2
      )

      assert Process.alive?(pid)

      state = PipelineExecutor.get_state(pid)
      assert state.design_doc == "docs/plans/2026-01-19-test-design.md"
      assert state.status == :running
      assert state.current_node == "step-1"
    end
  end

  describe "get_state/1" do
    test "returns current pipeline state", %{project_path: project_path} do
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

      state = PipelineExecutor.get_state(pid)

      assert state.run_id =~ ~r/^run-/
      assert state.current_node == "step-1"
      assert state.completed_nodes == []
      assert state.status == :running
    end
  end

  describe "node_outputs tracking" do
    test "initial state has empty node_outputs", %{project_path: project_path} do
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

      state = PipelineExecutor.get_state(pid)
      assert state.node_outputs == %{}
    end
  end
end
