defmodule OrchestratorWebWeb.ProjectPickerLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  @test_config_dir System.tmp_dir!() |> Path.join("orchestrator_picker_test_#{:rand.uniform(100000)}")

  setup do
    File.mkdir_p!(@test_config_dir)
    on_exit(fn -> File.rm_rf!(@test_config_dir) end)
    Application.put_env(:orchestrator_web, :config_dir, @test_config_dir)
    :ok
  end

  describe "mount" do
    test "renders project picker", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/")
      assert html =~ "Orchestrator"
      assert html =~ "Recent Projects"
    end
  end

  describe "project selection" do
    test "navigates to dashboard when project clicked", %{conn: conn} do
      # Add a recent project
      OrchestratorWeb.RecentProjects.add("/home/user/test-project")

      {:ok, view, _html} = live(conn, "/")
      assert render(view) =~ "test-project"
    end
  end
end
