defmodule OrchestratorWebWeb.PipelineListLiveTest do
  # async: false because test modifies global Application.put_env(:projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{WorkUnit, WorkTree}

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_list_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  describe "async mount" do
    test "mount returns immediately with loading state", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/projects/test-project/runs")

      # Should show loading state initially (or data if already loaded)
      # The key test is that mount doesn't timeout
      assert html =~ "test-project" or html =~ "loading"
    end
  end

  describe "mount" do
    test "renders pipeline list with project name", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)
      assert html =~ "test-project"
      assert html =~ "Design Documents"
    end

    test "shows design docs from docs/plans/", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/feature-design.md"), "# Feature")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)
      assert html =~ "feature-design.md"
    end
  end

  describe "toggle section" do
    test "clicking section header expands/collapses it", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")

      # Click to expand
      html = view |> element("[phx-click='toggle_section']") |> render_click()
      assert html =~ "No runs yet"
    end
  end

  describe "auto-expansion" do
    test "auto-expands sections with running pipelines", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      # Create a running pipeline
      run = create_run(project_path, "docs/plans/test-design.md", :running)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)

      # Section should be expanded (shows run details)
      assert html =~ short_id(run.id)
      assert html =~ "Running"
    end

    test "auto-expands sections with recent pipelines (started within 24h)", %{
      conn: conn,
      project_path: project_path
    } do
      File.write!(Path.join(project_path, "docs/plans/recent-design.md"), "# Recent")

      # Create a completed pipeline started 1 hour ago
      run = create_run_at(project_path, "docs/plans/recent-design.md", :completed, -3600)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)

      # Section should be expanded
      assert html =~ short_id(run.id)
    end

    test "does not expand sections with old pipelines", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/old-design.md"), "# Old")

      # Create a pipeline started 2 days ago
      run = create_run_at(project_path, "docs/plans/old-design.md", :completed, -172_800)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)

      # Section should NOT be expanded (no run details visible by default)
      # The collapsed section shows the doc name but not run details
      refute html =~ short_id(run.id)
    end
  end

  describe "real-time updates" do
    test "updates status when pipeline event received", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

      # Create a pending pipeline
      run = create_run(project_path, "docs/plans/test-design.md", :pending)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load to complete
      html = render(view)

      # Initially shows pending
      assert html =~ "Pending"

      # Update units to running
      units = %{
        "write-plan" => %WorkUnit{
          id: "write-plan",
          title: "write-plan",
          type: :implement,
          data: %{},
          status: :running,
          assigned_to: "agent-test",
          started_at: DateTime.utc_now()
        }
      }
      :ok = WorkTree.Persistence.save(project_path, run.id, units)

      # Simulate pipeline event
      send(view.pid, {:pipeline_event, run.id, :node_started})

      # Should now show running
      html = render(view)
      assert html =~ "Running"
    end
  end

  describe "start run" do
    test "Run button is visible for design docs", %{conn: conn, project_path: project_path} do
      # Create design doc
      File.write!(Path.join(project_path, "docs/plans/start-test-design.md"), "# Test")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      html = render(view)

      # Run button should be visible in the section header
      assert html =~ "start_run"
      assert html =~ "start-test-design.md"
    end
  end

  describe "edit pipeline" do
    test "Edit button is visible for each design doc", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/edit-test-design.md"), "# Edit Test")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      html = render(view)

      assert html =~ "edit_pipeline"
      assert html =~ "Edit"
    end

    test "clicking Edit opens the DAG editor for that doc", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/editor-test-design.md"), "# Editor Test")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async load
      _html = render(view)

      # Click the edit button
      html = view |> element("[phx-click='edit_pipeline']") |> render_click()

      # DAG editor component should now be visible
      assert html =~ "dag-editor"
    end

    test "closing DAG editor hides it", %{conn: conn, project_path: project_path} do
      File.write!(Path.join(project_path, "docs/plans/close-test-design.md"), "# Close Test")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      _html = render(view)

      # Open the editor
      _html = view |> element("[phx-click='edit_pipeline']") |> render_click()

      # Send the close message from DAGEditor
      send(view.pid, :close_dag_editor)
      html = render(view)

      # DAG editor should be gone
      refute html =~ "dag-editor"
    end
  end

  describe "loading fan-out tree data" do
    test "page loads without crash when run contains fan-out tree with various unit types", %{
      conn: conn,
      project_path: project_path
    } do
      File.write!(Path.join(project_path, "docs/plans/fanout-design.md"), "# Fan-out")

      run = create_fan_out_run(project_path, "docs/plans/fanout-design.md")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      html = render(view)

      # Page loads without crash and shows the run
      assert html =~ short_id(run.id)
      # Should show mixed status (has running children)
      assert html =~ "Running"
    end

    test "page loads with multiple unit types in persisted tree", %{
      conn: conn,
      project_path: project_path
    } do
      File.write!(Path.join(project_path, "docs/plans/types-design.md"), "# Types")

      run_id = "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"

      units = %{
        "research-step" => %WorkUnit{
          id: "research-step", title: "Research", type: :research,
          data: %{}, status: :completed, completed_at: DateTime.utc_now()
        },
        "implement-step" => %WorkUnit{
          id: "implement-step", title: "Implement", type: :implement,
          data: %{}, status: :completed, blocked_by: ["research-step"],
          completed_at: DateTime.utc_now()
        },
        "review-step" => %WorkUnit{
          id: "review-step", title: "Review", type: :review,
          data: %{}, status: :completed, blocked_by: ["implement-step"],
          completed_at: DateTime.utc_now()
        },
        "assess-step" => %WorkUnit{
          id: "assess-step", title: "Assess", type: :assess,
          data: %{}, status: :completed, blocked_by: ["review-step"],
          completed_at: DateTime.utc_now()
        },
        "complete-step" => %WorkUnit{
          id: "complete-step", title: "Complete", type: :complete,
          data: %{}, status: :completed, blocked_by: ["assess-step"],
          completed_at: DateTime.utc_now()
        }
      }

      :ok = WorkTree.Persistence.save(project_path, run_id, units)
      :ok = WorkTree.Persistence.save_metadata(project_path, run_id, %{
        "template_source" => "docs/plans/types-design.md",
        "started_at" => DateTime.to_iso8601(DateTime.utc_now())
      })

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      html = render(view)

      assert html =~ short_id(run_id)
      assert html =~ "Completed"
    end
  end

  # Helper functions

  defp create_run(project_path, template_source, status) do
    create_run_at(project_path, template_source, status, 0)
  end

  defp create_run_at(project_path, template_source, status, seconds_offset) do
    run_id = "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"

    unit_status = case status do
      :running -> :running
      :completed -> :completed
      :failed -> :failed
      _ -> :pending
    end

    units = %{
      "write-plan" => %WorkUnit{
        id: "write-plan",
        title: "write-plan",
        type: :implement,
        data: %{},
        status: unit_status,
        assigned_to: if(unit_status == :running, do: "agent-test"),
        started_at: if(unit_status in [:running, :completed], do: DateTime.utc_now()),
        completed_at: if(unit_status == :completed, do: DateTime.utc_now()),
        error: if(unit_status == :failed, do: "test failure")
      }
    }

    started_at = DateTime.add(DateTime.utc_now(), seconds_offset, :second)

    :ok = WorkTree.Persistence.save(project_path, run_id, units)
    :ok = WorkTree.Persistence.save_metadata(project_path, run_id, %{
      "template_source" => template_source,
      "commit_sha" => "abc123#{:rand.uniform(1000)}",
      "started_at" => DateTime.to_iso8601(started_at)
    })

    %{
      id: run_id,
      template_source: template_source,
      commit_sha: "abc123#{:rand.uniform(1000)}",
      started_at: started_at,
      status: status
    }
  end

  defp create_fan_out_run(project_path, template_source) do
    run_id = "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"

    units = %{
      "create-beads" => %WorkUnit{
        id: "create-beads", title: "Create Beads", type: :implement,
        data: %{}, status: :completed, completed_at: DateTime.utc_now()
      },
      "worker" => %WorkUnit{
        id: "worker", title: "Worker Group", type: :implement,
        data: %{}, status: :pending, blocked_by: ["create-beads"]
      },
      "bead-1-worker" => %WorkUnit{
        id: "bead-1-worker", title: "Auth Worker", type: :implement,
        parent: "worker", data: %{"bead_id" => "bead-1"},
        status: :completed, blocked_by: ["create-beads"],
        completed_at: DateTime.utc_now()
      },
      "bead-1-review" => %WorkUnit{
        id: "bead-1-review", title: "Auth Review", type: :review,
        parent: "worker", data: %{"bead_id" => "bead-1"},
        status: :running, blocked_by: ["bead-1-worker"],
        assigned_to: "agent-1", started_at: DateTime.utc_now()
      },
      "bead-2-worker" => %WorkUnit{
        id: "bead-2-worker", title: "API Worker", type: :implement,
        parent: "worker", data: %{"bead_id" => "bead-2"},
        status: :failed, blocked_by: ["create-beads"],
        error: "missing_tool"
      },
      "finish" => %WorkUnit{
        id: "finish", title: "Finish", type: :complete,
        data: %{}, status: :pending, blocked_by: ["worker"]
      }
    }

    :ok = WorkTree.Persistence.save(project_path, run_id, units)
    :ok = WorkTree.Persistence.save_metadata(project_path, run_id, %{
      "template_source" => template_source,
      "started_at" => DateTime.to_iso8601(DateTime.utc_now())
    })

    %{id: run_id, template_source: template_source}
  end

  defp short_id("run-" <> rest), do: "run-#{String.slice(rest, 0, 8)}"
end
