defmodule OrchestratorWebWeb.PipelineVisibilityIntegrationTest do
  @moduledoc """
  Integration test for the pipeline visibility workflow:
  list view -> detail view -> back to list
  """
  # async: false because test modifies global Application.put_env(:projects_base_path)
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{WorkUnit, WorkTree}

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("visibility_int_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create design docs
    File.write!(Path.join(project_dir, "docs/plans/feature-a-design.md"), "# Feature A")
    File.write!(Path.join(project_dir, "docs/plans/feature-b-design.md"), "# Feature B")

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  describe "full workflow navigation" do
    test "list -> detail -> back navigation works", %{conn: conn, project_path: project_path} do
      # Create some runs
      run1 = create_run(project_path, "docs/plans/feature-a-design.md", :completed)
      run2 = create_run(project_path, "docs/plans/feature-a-design.md", :running)
      _run3 = create_run(project_path, "docs/plans/feature-b-design.md", :failed)

      # Visit list view
      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Should see both design docs
      assert html =~ "feature-a-design.md"
      assert html =~ "feature-b-design.md"

      # Feature A should be expanded (has running pipeline)
      # The short_id truncates after 8 chars of the hex part
      assert html =~ short_id(run1.id)
      assert html =~ short_id(run2.id)

      # The run should show as Running
      assert html =~ "Running"

      # Click on running pipeline link - this is a regular <a href> link
      # LiveViewTest.element/3 finds the link, render_click navigates
      # Since it's a regular link (not live_patch/live_redirect), we navigate directly
      {:ok, detail_view, _detail_html} = live(conn, "/projects/test-project/runs/#{run2.id}")
      # Wait for async data load
      detail_html = render(detail_view)

      # Should be on detail page
      assert detail_html =~ "Back to pipelines"
      assert detail_html =~ "Pipeline Progress"

      # Verify the run info is displayed
      assert detail_html =~ short_id(run2.id)

      # Navigate back to list using regular link
      {:ok, list_view, _list_html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      list_html = render(list_view)

      # Should be back on list
      assert list_html =~ "Design Documents"
      assert list_html =~ "feature-a-design.md"
    end

    test "clicking on run in list navigates to detail", %{conn: conn, project_path: project_path} do
      # Create a run
      run = create_run(project_path, "docs/plans/feature-a-design.md", :running)

      # Visit list view
      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Verify the run link exists and has correct href
      assert html =~ ~r/href="\/projects\/test-project\/runs\/#{run.id}"/
    end
  end

  describe "status display" do
    test "shows correct status colors and text for different run states", %{
      conn: conn,
      project_path: project_path
    } do
      _completed = create_run(project_path, "docs/plans/feature-a-design.md", :completed)
      _running = create_run(project_path, "docs/plans/feature-a-design.md", :running)
      _failed = create_run(project_path, "docs/plans/feature-b-design.md", :failed)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Verify statuses are displayed
      assert html =~ "Completed"
      assert html =~ "Running"
      assert html =~ "Failed"
    end

    test "shows run count for each design doc", %{conn: conn, project_path: project_path} do
      # Create multiple runs for feature-a
      create_run(project_path, "docs/plans/feature-a-design.md", :completed)
      create_run(project_path, "docs/plans/feature-a-design.md", :running)

      # Single run for feature-b
      create_run(project_path, "docs/plans/feature-b-design.md", :failed)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Feature A should show (2 runs)
      assert html =~ "(2 runs)"
      # Feature B should show (1 runs)
      assert html =~ "(1 runs)"
    end
  end

  describe "auto-expansion" do
    test "sections with running pipelines are auto-expanded", %{
      conn: conn,
      project_path: project_path
    } do
      run = create_run(project_path, "docs/plans/feature-a-design.md", :running)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # The run ID should be visible (section is expanded)
      assert html =~ short_id(run.id)
    end

    test "sections with old completed pipelines are not auto-expanded", %{
      conn: conn,
      project_path: project_path
    } do
      # Create an old run (2 days ago)
      run = create_old_run(project_path, "docs/plans/feature-a-design.md", :completed, -172_800)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # The run ID should NOT be visible (section is collapsed)
      refute html =~ short_id(run.id)
    end

    test "sections with recent completed pipelines are auto-expanded", %{
      conn: conn,
      project_path: project_path
    } do
      # Create a recent run (1 hour ago)
      run = create_old_run(project_path, "docs/plans/feature-a-design.md", :completed, -3600)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # The run ID should be visible (section is expanded)
      assert html =~ short_id(run.id)
    end
  end

  describe "toggle sections" do
    test "clicking on collapsed section expands it", %{conn: conn, project_path: project_path} do
      # Create an old run so section is collapsed by default
      run = create_old_run(project_path, "docs/plans/feature-a-design.md", :completed, -172_800)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Initially collapsed - run ID not visible
      refute html =~ short_id(run.id)

      # Click to expand
      html =
        view
        |> element("[phx-click='toggle_section'][phx-value-doc='docs/plans/feature-a-design.md']")
        |> render_click()

      # Now the run ID should be visible
      assert html =~ short_id(run.id)
    end

    test "clicking on expanded section collapses it", %{conn: conn, project_path: project_path} do
      # Create a running run so section is expanded by default
      run = create_run(project_path, "docs/plans/feature-a-design.md", :running)

      {:ok, view, _html} = live(conn, "/projects/test-project/runs")
      # Wait for async data load
      html = render(view)

      # Initially expanded - run ID visible
      assert html =~ short_id(run.id)

      # Click to collapse
      html =
        view
        |> element("[phx-click='toggle_section'][phx-value-doc='docs/plans/feature-a-design.md']")
        |> render_click()

      # Now the run ID should not be visible
      refute html =~ short_id(run.id)
    end
  end

  describe "detail view displays run information" do
    test "shows pipeline progress and run metadata", %{conn: conn, project_path: project_path} do
      run = create_run_with_multiple_units(project_path, "docs/plans/feature-a-design.md")

      {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run.id}")
      # Wait for async data load
      html = render(view)

      # Should show pipeline progress
      assert html =~ "Pipeline Progress"

      # Should show template source
      assert html =~ "feature-a-design.md"

      # Should show commit sha (truncated)
      assert html =~ String.slice(run.commit_sha, 0, 7)

      # Should show back link
      assert html =~ "Back to pipelines"
    end

    test "redirects with error for non-existent run", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/runs/run-nonexistent12345")

      # Wait for async redirect after handle_info processes the error
      flash = assert_redirect(view, "/projects/test-project")
      assert flash["error"] =~ "Pipeline run not found"
    end
  end

  # Helper functions

  defp create_run(project_path, template_source, status) do
    create_old_run(project_path, template_source, status, 0)
  end

  defp create_old_run(project_path, template_source, status, seconds_ago) do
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

    started_at = DateTime.add(DateTime.utc_now(), seconds_ago, :second)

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

  defp create_run_with_multiple_units(project_path, template_source) do
    run_id = "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"
    commit_sha = "def456#{:rand.uniform(1000)}"

    units = %{
      "write-plan" => %WorkUnit{
        id: "write-plan",
        title: "write-plan",
        type: :implement,
        data: %{},
        status: :completed,
        completed_at: DateTime.utc_now()
      },
      "implement" => %WorkUnit{
        id: "implement",
        title: "implement",
        type: :implement,
        data: %{},
        status: :running,
        assigned_to: "agent-test",
        started_at: DateTime.utc_now(),
        blocked_by: ["write-plan"]
      }
    }

    :ok = WorkTree.Persistence.save(project_path, run_id, units)
    :ok = WorkTree.Persistence.save_metadata(project_path, run_id, %{
      "template_source" => template_source,
      "commit_sha" => commit_sha,
      "started_at" => DateTime.to_iso8601(DateTime.utc_now())
    })

    %{
      id: run_id,
      template_source: template_source,
      commit_sha: commit_sha,
      started_at: DateTime.utc_now(),
      status: :running
    }
  end

  defp short_id("run-" <> rest), do: "run-#{String.slice(rest, 0, 8)}"
end
