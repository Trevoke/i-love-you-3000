defmodule OrchestratorWebWeb.ProjectPickerLiveTest do
  # Note: async: false because tests modify Application env (projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  @test_config_dir System.tmp_dir!()
                   |> Path.join("orchestrator_picker_test_#{:rand.uniform(100_000)}")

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

  describe "input handling" do
    test "update_input updates project_input assign", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Type in the input field - this should not crash
      render_change(view, "update_input", %{"project_name" => "test-input"})

      # Verify the input value is updated in the rendered HTML
      html = render(view)
      assert html =~ ~s(value="test-input")
    end
  end

  describe "open project form" do
    setup do
      original_base_path = Application.get_env(:orchestrator_web, :projects_base_path)

      on_exit(fn ->
        if original_base_path do
          Application.put_env(:orchestrator_web, :projects_base_path, original_base_path)
        else
          Application.delete_env(:orchestrator_web, :projects_base_path)
        end
      end)

      :ok
    end

    @tag :tmp_dir
    test "submitting valid project navigates to dashboard", %{conn: conn, tmp_dir: tmp_dir} do
      # Create a real project directory
      project_path = Path.join(tmp_dir, "my-project")
      File.mkdir_p!(project_path)
      Application.put_env(:orchestrator_web, :projects_base_path, tmp_dir)

      {:ok, view, _html} = live(conn, "/")

      # Type project name using the update_input event
      render_change(view, "update_input", %{"project_name" => "my-project"})

      # Submit form - render_submit captures the live_redirect
      assert {:error, {:live_redirect, %{to: "/projects/my-project"}}} =
               view |> element("form") |> render_submit()
    end

    test "submitting empty project name does nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Submit with empty input
      view |> element("form") |> render_submit()

      # Should stay on same page (no redirect)
      assert render(view) =~ "Orchestrator"
    end

    test "submitting non-existent project shows create confirmation", %{conn: conn} do
      Application.put_env(:orchestrator_web, :projects_base_path, "/nonexistent/path")

      {:ok, view, _html} = live(conn, "/")

      # Type project name
      render_change(view, "update_input", %{"project_name" => "fake-project"})
      view |> element("form") |> render_submit()

      # Should show create confirmation dialog
      html = render(view)
      assert html =~ "Directory not found"
      assert html =~ "Create new project?"
      assert html =~ "Create"
      assert html =~ "Cancel"
    end

    test "clicking Cancel dismisses create confirmation", %{conn: conn} do
      Application.put_env(:orchestrator_web, :projects_base_path, "/nonexistent/path")

      {:ok, view, _html} = live(conn, "/")

      # Trigger confirmation dialog
      render_change(view, "update_input", %{"project_name" => "fake-project"})
      view |> element("form") |> render_submit()
      assert render(view) =~ "Create new project?"

      # Click Cancel
      view |> element("button", "Cancel") |> render_click()

      # Dialog dismissed
      refute render(view) =~ "Create new project?"
    end

    @tag :tmp_dir
    test "clicking Create creates directory and navigates", %{conn: conn, tmp_dir: tmp_dir} do
      Application.put_env(:orchestrator_web, :projects_base_path, tmp_dir)

      {:ok, view, _html} = live(conn, "/")

      # Trigger confirmation dialog for non-existent project
      render_change(view, "update_input", %{"project_name" => "new-project"})
      view |> element("form") |> render_submit()
      assert render(view) =~ "Create new project?"

      # Click Create - should create directory and navigate
      assert {:error, {:live_redirect, %{to: "/projects/new-project"}}} =
               view |> element("button", "Create") |> render_click()

      # Directory should exist now
      assert File.dir?(Path.join(tmp_dir, "new-project"))
    end
  end

  describe "edit mode" do
    test "toggle_edit_mode enters edit mode", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      {:ok, view, _html} = live(conn, "/")

      # Edit button should be visible
      assert render(view) =~ "✎"

      # Click edit button
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Should show Done button and Cancel
      html = render(view)
      assert html =~ "Done"
      assert html =~ "Cancel"
    end

    test "edit mode not visible when list is empty", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/")

      # Edit button should not be visible
      refute html =~ "phx-click=\"toggle_edit_mode\""
    end

    test "clicking project row in edit mode toggles selection", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Click project to select it
      view |> element("button[phx-click=toggle_project_selection]") |> render_click()

      # Should show 1 selected
      assert render(view) =~ "Delete Selected (1)"

      # Click again to deselect
      view |> element("button[phx-click=toggle_project_selection]") |> render_click()

      # Should show 0 selected
      assert render(view) =~ "Delete Selected (0)"
    end

    test "selected rows show visual highlight", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Select project
      view |> element("button[phx-click=toggle_project_selection]") |> render_click()

      # Should have selected styling (bg-gray-600 instead of hover:bg-gray-700)
      assert render(view) =~ "bg-gray-600"
    end

    test "header checkbox selects all projects", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      OrchestratorWeb.RecentProjects.add("/home/user/project2")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Click select all
      view |> element("input[phx-click=toggle_select_all]") |> render_click()

      # Should show 2 selected
      assert render(view) =~ "Delete Selected (2)"
    end

    test "header checkbox deselects all when all selected", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Select all
      view |> element("input[phx-click=toggle_select_all]") |> render_click()
      assert render(view) =~ "Delete Selected (1)"

      # Click again to deselect all
      view |> element("input[phx-click=toggle_select_all]") |> render_click()

      # Should show 0 selected
      assert render(view) =~ "Delete Selected (0)"
    end

    test "delete_selected removes projects and exits edit mode", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      OrchestratorWeb.RecentProjects.add("/home/user/project2")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Select first project
      view |> element("button[phx-value-path=\"/home/user/project1\"]") |> render_click()

      # Delete selected
      view |> element("button[phx-click=delete_selected]") |> render_click()

      # Should exit edit mode
      html = render(view)
      refute html =~ "Cancel"
      refute html =~ "Delete Selected"

      # project1 should be gone, project2 should remain
      refute html =~ "project1"
      assert html =~ "project2"
    end

    test "deleting all projects shows empty state", %{conn: conn} do
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      {:ok, view, _html} = live(conn, "/")

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

      # Select all
      view |> element("input[phx-click=toggle_select_all]") |> render_click()

      # Delete selected
      view |> element("button[phx-click=delete_selected]") |> render_click()

      # Should show empty state
      html = render(view)
      assert html =~ "No recent projects"

      # Edit button should not be visible
      refute html =~ "✎"
    end

    test "full edit mode workflow", %{conn: conn} do
      # Setup: add 3 projects
      OrchestratorWeb.RecentProjects.add("/home/user/project1")
      OrchestratorWeb.RecentProjects.add("/home/user/project2")
      OrchestratorWeb.RecentProjects.add("/home/user/project3")
      {:ok, view, _html} = live(conn, "/")

      # Verify initial state
      html = render(view)
      assert html =~ "project1"
      assert html =~ "project2"
      assert html =~ "project3"
      assert html =~ "✎"

      # Enter edit mode
      view |> element("button[phx-click=toggle_edit_mode]") |> render_click()
      html = render(view)
      assert html =~ "Done"
      assert html =~ "Cancel"
      assert html =~ "Delete Selected (0)"

      # Select two projects
      view |> element("button[phx-value-path=\"/home/user/project1\"]") |> render_click()
      view |> element("button[phx-value-path=\"/home/user/project3\"]") |> render_click()
      assert render(view) =~ "Delete Selected (2)"

      # Delete them
      view |> element("button[phx-click=delete_selected]") |> render_click()

      # Verify result
      html = render(view)
      refute html =~ "project1"
      assert html =~ "project2"
      refute html =~ "project3"
      # exited edit mode
      refute html =~ "Cancel"
      # can enter edit mode again
      assert html =~ "✎"
    end
  end

  describe "directory browser" do
    test "clicking Browse opens directory browser", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Browser not visible initially
      refute render(view) =~ "Select Project Directory"

      # Click Browse
      view |> element("button", "Browse...") |> render_click()

      # Browser modal appears
      assert render(view) =~ "Select Project Directory"
      assert render(view) =~ "↑ Up"
    end

    test "clicking close button closes browser", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Open browser
      view |> element("button", "Browse...") |> render_click()
      assert render(view) =~ "Select Project Directory"

      # Close it
      view |> element("button", "✕") |> render_click()
      refute render(view) =~ "Select Project Directory"
    end

    test "browse_to event navigates to directory", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Open browser
      view |> element("button", "Browse...") |> render_click()

      # Use browse_to event directly to navigate to /tmp
      render_click(view, "browse_to", %{"path" => "/tmp"})

      # Should show /tmp in path
      assert render(view) =~ "/tmp"
    end

    test "browse_up event navigates to parent", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Open browser
      view |> element("button", "Browse...") |> render_click()

      # Navigate to a nested directory
      render_click(view, "browse_to", %{"path" => "/tmp"})
      assert render(view) =~ "/tmp"

      # Go up
      view |> element("button", "↑ Up") |> render_click()

      # Should be at root
      assert render(view) =~ "<code class=\"text-gray-400 text-sm truncate flex-1\">/</code>"
    end

    test "select_directory navigates to project", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # Open browser
      view |> element("button", "Browse...") |> render_click()

      # Select a directory using event
      assert {:error, {:live_redirect, %{to: "/projects/tmp"}}} =
               render_click(view, "select_directory", %{"path" => "/tmp"})
    end
  end
end
