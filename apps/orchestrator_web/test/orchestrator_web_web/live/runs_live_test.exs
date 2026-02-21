defmodule OrchestratorWebWeb.RunsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("runs_live_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  test "renders with project layout and Runs tab active", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/runs")
    html = render(view)

    assert html =~ "Pipeline"
    assert html =~ "Agents"
    assert html =~ "Runs"
    assert html =~ "test-project"
    assert html =~ "Design Documents"
  end

  test "shows design docs", %{conn: conn, project_path: project_path} do
    File.write!(Path.join(project_path, "docs/plans/my-feature-design.md"), "# Feature")

    {:ok, view, _html} = live(conn, "/projects/test-project/runs")
    html = render(view)

    assert html =~ "my-feature-design.md"
  end
end
