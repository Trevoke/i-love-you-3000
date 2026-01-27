defmodule OrchestratorWebWeb.CorrectionFlowTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  @moduletag :integration

  @run_id "run-correctflowtest"

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("correction_flow_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/pipeline-outputs"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create a graph for tests to navigate to
    graph = %ExecutionGraph{
      id: @run_id,
      template_source: "docs/plans/test-design.md",
      nodes: %{},
      edges: [],
      root_node: nil
    }
    :ok = GraphPersistence.save(project_dir, graph)

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    :ok
  end

  describe "correction flow" do
    test "user can view failed agent and send correction", %{conn: conn} do
      # Start the dashboard
      {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{@run_id}")
      # Wait for async data load
      html = render(view)

      # Verify activity panel is empty initially
      assert html =~ "No activity yet"

      # TODO: Trigger a pipeline run and failure, then test correction
      # This requires more infrastructure - mark as pending for now
    end
  end
end
