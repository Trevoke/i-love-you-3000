defmodule OrchestratorWebWeb.Components.DAGEditorTest do
  # Note: async: false because tests modify Application env (projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{WorkUnit, WorkTree}

  setup do
    test_project_dir = System.tmp_dir!() |> Path.join("dag_editor_test_#{:rand.uniform(100_000)}")

    File.mkdir_p!(test_project_dir)
    File.mkdir_p!(Path.join(test_project_dir, ".i-love-you-3000/skills"))

    # Create empty DAG
    dag_path = Path.join(test_project_dir, ".i-love-you-3000/dag.json")
    File.write!(dag_path, ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, Path.dirname(test_project_dir))

    # Create a work tree for tests to navigate to
    run_id = "run-dageditortest12"
    units = %{
      "step-1" => WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{}})
    }
    :ok = WorkTree.Persistence.save(test_project_dir, run_id, units)
    :ok = WorkTree.Persistence.save_metadata(test_project_dir, run_id, %{
      "template_source" => "docs/plans/test-design.md",
      "started_at" => DateTime.to_iso8601(DateTime.utc_now())
    })

    on_exit(fn -> File.rm_rf!(test_project_dir) end)

    {:ok, project_name: Path.basename(test_project_dir), run_id: run_id}
  end

  describe "DAG editor" do
    test "clicking Add Node creates a new node", %{conn: conn, project_name: project_name, run_id: run_id} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()

      # Initially no nodes
      assert render(view) =~ "No nodes yet"

      # Add a node
      view |> element("button", "+ Add Node") |> render_click()

      # New node appears
      assert render(view) =~ "New Node"
      refute render(view) =~ "No nodes yet"
    end

    test "clicking close button closes DAG editor", %{conn: conn, project_name: project_name, run_id: run_id} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()
      assert render(view) =~ "+ Add Node"

      # Close it - use the close button inside DAG editor specifically
      view |> element("#dag-editor button[phx-click=close]") |> render_click()

      # Modal gone
      refute render(view) =~ "+ Add Node"
    end

    test "clicking edit node opens node editor", %{conn: conn, project_name: project_name, run_id: run_id} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor and add a node
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Node") |> render_click()

      # Click edit button
      view |> element("button", "✎") |> render_click()

      # Node editor opens
      assert render(view) =~ "Edit Node"
      assert render(view) =~ "Save"
      assert render(view) =~ "Cancel"
    end

    test "node editor shows name and description fields", %{
      conn: conn,
      project_name: project_name,
      run_id: run_id
    } do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor, add node, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Node") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Verify form fields exist
      html = render(view)
      assert html =~ "Name"
      assert html =~ "Description"
      assert html =~ "Agent Config"
      assert html =~ "Prompt"
    end

    test "clicking Save closes node editor", %{conn: conn, project_name: project_name, run_id: run_id} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor, add node, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Node") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Save via form submission
      view |> element("form[phx-submit=save_node]") |> render_submit()

      # Editor closed
      refute render(view) =~ "Edit Node"
    end

    test "clicking Cancel closes node editor without saving", %{
      conn: conn,
      project_name: project_name,
      run_id: run_id
    } do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor, add node, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Node") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Cancel
      view |> element("button", "Cancel") |> render_click()

      # Editor closed
      refute render(view) =~ "Edit Node"
    end

    test "clicking delete removes node", %{conn: conn, project_name: project_name, run_id: run_id} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}/runs/#{run_id}")

      # Open DAG editor and add a node
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Node") |> render_click()
      assert render(view) =~ "New Node"

      # Delete it
      view |> element("button", "🗑") |> render_click()

      # Node gone
      assert render(view) =~ "No nodes yet"
    end
  end
end
