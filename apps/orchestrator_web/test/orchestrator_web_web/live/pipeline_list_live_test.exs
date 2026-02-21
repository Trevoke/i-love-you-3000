defmodule OrchestratorWebWeb.PipelineListLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pll_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    :ok
  end

  test "redirects to /runs tab", %{conn: conn} do
    {:error, {:live_redirect, %{to: to}}} = live(conn, "/projects/test-project")
    assert to == "/projects/test-project/runs"
  end
end
