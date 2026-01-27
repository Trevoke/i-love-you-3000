defmodule OrchestratorWebWeb.PipelineListLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_list_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  describe "mount" do
    test "renders pipeline list with project name", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/projects/test-project")
      assert html =~ "test-project"
      assert html =~ "Design Documents"
    end

    test "shows design docs from docs/plans/", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/feature-design.md"), "# Feature")

      {:ok, _view, html} = live(conn, "/projects/test-project")
      assert html =~ "feature-design.md"
    end
  end

  describe "toggle section" do
    test "clicking section header expands/collapses it", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      {:ok, view, _html} = live(conn, "/projects/test-project")

      # Click to expand
      html = view |> element("[phx-click='toggle_section']") |> render_click()
      assert html =~ "No runs yet"
    end
  end
end
