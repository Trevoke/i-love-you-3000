defmodule OrchestratorWebWeb.Components.PipelineStarterTest do
  # async: false because we modify Application env (projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  @run_id "run-pipestarttst123"

  setup do
    test_base_dir =
      Path.join(System.tmp_dir!(), "pipeline_starter_test_#{System.unique_integer([:positive])}")

    project_dir = Path.join(test_base_dir, "test-project")

    # Create project structure
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create design docs
    File.write!(
      Path.join(project_dir, "docs/plans/2026-01-19-feature-a-design.md"),
      "# Feature A"
    )

    File.write!(
      Path.join(project_dir, "docs/plans/2026-01-19-feature-b-design.md"),
      "# Feature B"
    )

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    # Create a graph for tests to navigate to
    graph = %ExecutionGraph{
      id: @run_id,
      template_source: "docs/plans/test-design.md",
      nodes: %{},
      edges: [],
      root_node: nil
    }
    :ok = GraphPersistence.save(project_dir, graph)

    on_exit(fn -> File.rm_rf(test_base_dir) end)
    :ok
  end

  test "shows available design docs when opened", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{@run_id}")

    # Click Start Pipeline button
    view |> element("button", "Start Pipeline") |> render_click()

    html = render(view)
    assert html =~ "Select Design Document"
    assert html =~ "feature-a-design.md"
    assert html =~ "feature-b-design.md"
  end

  test "shows max_workers input with default value", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{@run_id}")
    view |> element("button", "Start Pipeline") |> render_click()

    html = render(view)
    assert html =~ "Max Workers"
    assert html =~ ~s(value="3")
  end

  test "closes modal when Cancel clicked", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{@run_id}")

    view |> element("button", "Start Pipeline") |> render_click()
    assert render(view) =~ "Select Design Document"

    view |> element("button", "Cancel") |> render_click()
    refute render(view) =~ "Select Design Document"
  end
end
