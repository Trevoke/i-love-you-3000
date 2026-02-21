defmodule OrchestratorWebWeb.PipelineLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.DAG
  alias Orchestrator.AgentConfig

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))

    dag = %DAG{
      nodes: [
        %DAG.Node{id: "write-plan", name: "Write Plan", agent_config: "write-plan"},
        %DAG.Node{id: "implement", name: "Implement", agent_config: "implement"}
      ],
      edges: [%DAG.Edge{from: "write-plan", to: "implement"}]
    }

    DAG.save(project_dir, dag)

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Pipeline tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/pipeline")
    assert html =~ "Pipeline"
    assert html =~ "test-project"
  end

  test "shows DAG nodes in left panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")
    html = render(view)

    assert html =~ "Write Plan"
    assert html =~ "Implement"
  end

  test "clicking a node selects it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    html = view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()

    # Should show selection indicator (border-cyan-400 on the selected node)
    assert html =~ "border-cyan-400"
  end

  test "shows 'select a node' message when nothing selected", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")
    html = render(view)

    assert html =~ "Select a node"
  end

  test "can add a new node", %{conn: conn, project_dir: project_dir} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    view |> element("button", "+ Add Node") |> render_click()

    html = render(view)
    assert html =~ "New Node"

    # Verify persisted
    dag = DAG.load(project_dir)
    assert length(dag.nodes) == 3
  end

  test "can delete a node", %{conn: conn, project_dir: project_dir} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    # Select the node first
    view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()

    # Delete it
    view |> element("button[phx-click='delete_item']") |> render_click()

    html = render(view)
    refute html =~ "Implement"

    dag = DAG.load(project_dir)
    assert length(dag.nodes) == 1
  end

  test "clicking selected node again deselects it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    # Select
    view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()
    html = render(view)
    assert html =~ "border-cyan-400"

    # Click again to deselect
    view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()
    html = render(view)

    # Should show the "select a node" message again
    assert html =~ "Select a node"
  end

  test "deleting the selected node clears selection", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    # Select the node
    view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()

    # Delete it
    view |> element("button[phx-click='delete_item']") |> render_click()

    html = render(view)

    # Should show "Select a node" since selected node was deleted
    assert html =~ "Select a node"
  end

  test "shows node count when no node selected", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")
    html = render(view)

    assert html =~ "2 nodes in pipeline"
  end

  describe "right panel - node detail" do
    test "shows node properties when selected", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

      html =
        view
        |> element("[phx-click='select_node'][phx-value-id='write-plan']")
        |> render_click()

      assert html =~ "Write Plan"
      assert html =~ "write-plan"
    end

    test "shows agent config fields when node has agent", %{conn: conn, project_dir: project_dir} do
      config = %AgentConfig{
        name: "write-plan",
        type: :worker,
        system_prompt: "You write implementation plans",
        skills: ["write-plan"]
      }

      AgentConfig.save(config, project_dir)

      {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

      html =
        view
        |> element("[phx-click='select_node'][phx-value-id='write-plan']")
        |> render_click()

      assert html =~ "You write implementation plans"
      assert html =~ "worker"
    end

    test "can save node name changes", %{conn: conn, project_dir: project_dir} do
      {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

      view
      |> element("[phx-click='select_node'][phx-value-id='write-plan']")
      |> render_click()

      view
      |> form("#node-form", %{
        "name" => "Write Implementation Plan",
        "description" => "Creates plans"
      })
      |> render_submit()

      # Reload the page and verify persistence
      {:ok, _view, html} = live(conn, "/projects/test-project/pipeline")
      assert html =~ "Write Implementation Plan"

      # Verify on disk
      dag = DAG.load(project_dir)
      node = Enum.find(dag.nodes, &(&1.id == "write-plan"))
      assert node.name == "Write Implementation Plan"
      assert node.description == "Creates plans"
    end

    test "can save agent config changes from pipeline tab", %{
      conn: conn,
      project_dir: project_dir
    } do
      config = %AgentConfig{
        name: "implement",
        type: :worker,
        system_prompt: "Original prompt",
        skills: []
      }

      AgentConfig.save(config, project_dir)

      {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

      view
      |> element("[phx-click='select_node'][phx-value-id='implement']")
      |> render_click()

      view
      |> form("#agent-config-form", %{
        "system_prompt" => "Updated prompt from pipeline"
      })
      |> render_submit()

      # Verify persisted
      {:ok, updated} = AgentConfig.load("implement", project_dir)
      assert updated.system_prompt == "Updated prompt from pipeline"
    end
  end
end
