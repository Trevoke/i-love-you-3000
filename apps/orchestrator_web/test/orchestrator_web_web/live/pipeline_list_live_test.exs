defmodule OrchestratorWebWeb.PipelineListLiveTest do
  # async: false because test modifies global Application.put_env(:projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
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

  describe "async mount" do
    test "mount returns immediately with loading state", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/projects/test-project")

      # Should show loading state initially (or data if already loaded)
      # The key test is that mount doesn't timeout
      assert html =~ "test-project" or html =~ "loading"
    end
  end

  describe "mount" do
    test "renders pipeline list with project name", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)
      assert html =~ "test-project"
      assert html =~ "Design Documents"
    end

    test "shows design docs from docs/plans/", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/feature-design.md"), "# Feature")

      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)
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

  describe "auto-expansion" do
    alias Orchestrator.ExecutionGraph
    alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

    test "auto-expands sections with running pipelines", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      # Create a running pipeline
      node = %ExecutionGraph.Node{
        id: "exec-autoexpand",
        node_type: "write-plan",
        status: :running,
        container_id: "agent-test"
      }

      graph = %ExecutionGraph{
        id: "run-autoexpand12345",
        template_source: "docs/plans/test-design.md",
        started_at: DateTime.utc_now(),
        nodes: %{node.id => node},
        edges: [],
        root_node: node.id
      }

      :ok = GraphPersistence.save(project_path, graph)

      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)

      # Section should be expanded (shows run details)
      assert html =~ "run-autoexpa"
      assert html =~ "Running"
    end

    test "auto-expands sections with recent pipelines (started within 24h)", %{
      conn: conn,
      project_path: project_path
    } do
      File.write!(Path.join(project_path, "docs/plans/recent-design.md"), "# Recent")

      # Create a completed pipeline started 1 hour ago
      graph = %ExecutionGraph{
        id: "run-recent1234567",
        template_source: "docs/plans/recent-design.md",
        started_at: DateTime.add(DateTime.utc_now(), -3600, :second),
        nodes: %{},
        edges: [],
        root_node: nil
      }

      :ok = GraphPersistence.save(project_path, graph)

      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)

      # Section should be expanded
      assert html =~ "run-recent12"
    end

    test "does not expand sections with old pipelines", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/old-design.md"), "# Old")

      # Create a pipeline started 2 days ago
      graph = %ExecutionGraph{
        id: "run-oldpipeline12",
        template_source: "docs/plans/old-design.md",
        # 48 hours ago
        started_at: DateTime.add(DateTime.utc_now(), -172_800, :second),
        nodes: %{},
        edges: [],
        root_node: nil
      }

      :ok = GraphPersistence.save(project_path, graph)

      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)

      # Section should NOT be expanded (no run details visible by default)
      # The collapsed section shows the doc name but not run details
      refute html =~ "run-oldpipel"
    end
  end

  describe "real-time updates" do
    alias Orchestrator.ExecutionGraph
    alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

    test "updates status when pipeline event received", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      # Create a pending pipeline
      node = %ExecutionGraph.Node{
        id: "exec-realtime",
        node_type: "write-plan",
        status: :pending
      }

      graph = %ExecutionGraph{
        id: "run-realtime123456",
        template_source: "docs/plans/test-design.md",
        started_at: DateTime.utc_now(),
        nodes: %{node.id => node},
        edges: [],
        root_node: node.id
      }

      :ok = GraphPersistence.save(project_path, graph)

      {:ok, view, _html} = live(conn, "/projects/test-project")
      # Wait for async data load to complete
      html = render(view)

      # Initially shows pending
      assert html =~ "Pending"

      # Update graph to running
      updated_node = %{node | status: :running, container_id: "agent-test"}
      updated_graph = %{graph | nodes: %{node.id => updated_node}}
      :ok = GraphPersistence.save(project_path, updated_graph)

      # Simulate pipeline event
      send(view.pid, {:pipeline_event, graph.id, :node_started})

      # Should now show running
      html = render(view)
      assert html =~ "Running"
    end
  end

  describe "start run" do
    test "clicking Run button starts pipeline and redirects to detail", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/start-test-design.md"), "# Test")

      # Create dag.json with at least one node
      dag_content = Jason.encode!(%{
        "nodes" => [%{"id" => "write-plan", "agent_config" => "write-plan"}],
        "edges" => []
      })
      File.write!(Path.join(project_path, ".i-love-you-3000/dag.json"), dag_content)

      {:ok, view, _html} = live(conn, "/projects/test-project")

      # Expand the section first so the Run button is visible
      view |> element("[phx-click='toggle_section'][phx-value-doc='docs/plans/start-test-design.md']") |> render_click()

      # Click Run button - this should redirect
      result = view |> element("button[phx-click='start_run'][phx-value-doc='docs/plans/start-test-design.md']") |> render_click()

      # Should redirect to a runs URL (push_navigate returns live_redirect)
      assert {:error, {:live_redirect, %{to: path}}} = result
      assert path =~ ~r"/projects/test-project/runs/run-"
    end
  end
end
