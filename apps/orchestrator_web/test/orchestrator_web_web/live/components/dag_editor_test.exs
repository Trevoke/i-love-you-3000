defmodule OrchestratorWebWeb.Components.DAGEditorTest do
  # Note: async: false because tests modify Application env (projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup do
    test_project_dir = System.tmp_dir!() |> Path.join("dag_editor_test_#{:rand.uniform(100_000)}")

    File.mkdir_p!(test_project_dir)
    File.mkdir_p!(Path.join(test_project_dir, ".i-love-you-3000/skills"))

    # Create empty DAG
    dag_path = Path.join(test_project_dir, ".i-love-you-3000/dag.json")
    File.write!(dag_path, ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, Path.dirname(test_project_dir))

    on_exit(fn -> File.rm_rf!(test_project_dir) end)

    {:ok, project_name: Path.basename(test_project_dir)}
  end

  describe "DAG editor" do
    test "clicking Add Skill creates a new skill", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()

      # Initially no skills
      assert render(view) =~ "No skills yet"

      # Add a skill
      view |> element("button", "+ Add Skill") |> render_click()

      # New skill appears
      assert render(view) =~ "New Skill"
      refute render(view) =~ "No skills yet"
    end

    test "clicking close button closes DAG editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()
      assert render(view) =~ "+ Add Skill"

      # Close it - use the close button with phx-click=close
      view |> element("button[phx-click=close]") |> render_click()

      # Modal gone
      refute render(view) =~ "+ Add Skill"
    end

    test "clicking edit skill opens skill editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor and add a skill
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()

      # Click edit button
      view |> element("button", "✎") |> render_click()

      # Skill editor opens
      assert render(view) =~ "Edit:"
      assert render(view) =~ "Save"
      assert render(view) =~ "Cancel"
    end

    test "typing in skill editor textarea updates content", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Type in textarea
      view |> element("textarea[name=content]") |> render_change(%{"content" => "# My Skill\n\nDo the thing."})

      # Content shows in textarea
      assert render(view) =~ "My Skill"
    end

    test "clicking Save closes skill editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Save
      view |> element("button", "Save") |> render_click()

      # Editor closed
      refute render(view) =~ "Edit:"
    end

    test "clicking Cancel closes skill editor without saving", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Cancel
      view |> element("button", "Cancel") |> render_click()

      # Editor closed
      refute render(view) =~ "Edit:"
    end

    test "clicking delete removes skill", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor and add a skill
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      assert render(view) =~ "New Skill"

      # Delete it
      view |> element("button", "🗑") |> render_click()

      # Skill gone
      assert render(view) =~ "No skills yet"
    end
  end
end
