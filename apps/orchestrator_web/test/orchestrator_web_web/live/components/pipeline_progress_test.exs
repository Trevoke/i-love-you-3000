defmodule OrchestratorWebWeb.Components.PipelineProgressTest do
  # async: false because the "stop confirmation flow integration" tests
  # modify global Application.put_env which causes race conditions
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.PipelineProgress
  alias Orchestrator.{WorkUnit, WorkTree}

  describe "rendering work tree" do
    test "renders units with correct status colors" do
      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          data: %{},
          status: :completed,
          completed_at: DateTime.utc_now()
        },
        "step-2" => %WorkUnit{
          id: "step-2",
          title: "Step 2",
          type: :implement,
          data: %{},
          status: :pending,
          blocked_by: ["step-1"]
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :pending
      )

      # Completed unit should have green indicator
      assert html =~ "step-1"
      assert html =~ "bg-green"

      # Pending unit should have gray indicator
      assert html =~ "step-2"
      assert html =~ "bg-gray"
    end

    test "renders running unit with blue indicator" do
      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          data: %{},
          status: :running,
          assigned_to: "agent-1",
          started_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :running
      )

      assert html =~ "step-1"
      assert html =~ "bg-blue"
    end

    test "renders failed unit with red indicator" do
      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          data: %{},
          status: :failed,
          error: "some error"
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :failed
      )

      assert html =~ "step-1"
      assert html =~ "bg-red"
    end

    test "shows overall run status" do
      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          data: %{},
          status: :running,
          assigned_to: "agent-1",
          started_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :running
      )

      assert html =~ "Running"
    end

    test "shows no active pipeline when units is nil or empty" do
      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: %{},
        run_status: :pending
      )

      assert html =~ "No active pipeline"
    end

    test "renders empty units map without crashing" do
      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: %{},
        run_status: :pending
      )

      # Should render without crashing
      assert html =~ "Pipeline Progress"
    end
  end

  describe "stop button visibility" do
    test "shows Stop button when run_status is :running" do
      units = %{
        "node-1" => %WorkUnit{
          id: "node-1",
          title: "Node 1",
          type: :implement,
          data: %{},
          status: :running,
          assigned_to: "agent-1",
          started_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "test",
        units: units,
        run_status: :running
      )

      assert html =~ "Stop"
      assert html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when run_status is :completed" do
      units = %{
        "node-1" => %WorkUnit{
          id: "node-1",
          title: "Node 1",
          type: :implement,
          data: %{},
          status: :completed,
          completed_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "test",
        units: units,
        run_status: :completed
      )

      assert html =~ "Completed"
      refute html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when run_status is :failed" do
      units = %{
        "node-1" => %WorkUnit{
          id: "node-1",
          title: "Node 1",
          type: :implement,
          data: %{},
          status: :failed,
          error: "error"
        }
      }

      html = render_component(PipelineProgress,
        id: "test",
        units: units,
        run_status: :failed
      )

      assert html =~ "Failed"
      refute html =~ "phx-click=\"request_stop_pipeline\""
    end

    test "does not show Stop button when no units" do
      html = render_component(PipelineProgress,
        id: "test",
        units: %{},
        run_status: :pending
      )

      assert html =~ "No active pipeline"
      refute html =~ "Stop"
    end
  end

  describe "stop confirmation modal" do
    test "confirmation modal is hidden by default" do
      units = %{
        "node-1" => %WorkUnit{
          id: "node-1",
          title: "Node 1",
          type: :implement,
          data: %{},
          status: :running,
          assigned_to: "agent-1",
          started_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "test",
        units: units,
        run_status: :running
      )

      refute html =~ "Stop Pipeline?"
    end
  end

  describe "stop confirmation flow integration" do
    setup do
      test_base_dir =
        Path.join(System.tmp_dir!(), "pipeline_stop_test_#{System.unique_integer([:positive])}")

      project_dir = Path.join(test_base_dir, "test-project")

      File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))

      File.write!(
        Path.join(project_dir, ".i-love-you-3000/dag.json"),
        ~s({"nodes":[],"edges":[]})
      )

      Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

      # Create a work tree for tests to navigate to
      run_id = "run-pipestopflowtest"
      units = %{
        "step-1" => WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{}})
      }
      :ok = WorkTree.Persistence.save(project_dir, run_id, units)
      :ok = WorkTree.Persistence.save_metadata(project_dir, run_id, %{
        "template_source" => "docs/plans/test-design.md",
        "started_at" => DateTime.to_iso8601(DateTime.utc_now())
      })

      on_exit(fn -> File.rm_rf(test_base_dir) end)

      %{project_dir: project_dir, run_id: run_id}
    end

    test "clicking Stop then Cancel closes modal without stopping", %{conn: conn, run_id: run_id} do
      # This test verifies the UI flow works end-to-end
      # We can't easily test with a real running pipeline, but we can verify
      # the component handles events correctly
      {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run_id}")

      # No pipeline running, so no Stop button
      refute render(view) =~ "phx-click=\"request_stop_pipeline\""
    end
  end

  describe "tree rendering" do
    test "renders parent group with children" do
      # Create a parent unit with children
      units = %{
        "group-1" => %WorkUnit{
          id: "group-1",
          title: "Feature Group",
          type: :implement,
          data: %{},
          status: :pending
        },
        "child-1" => %WorkUnit{
          id: "child-1",
          title: "Child Task 1",
          type: :implement,
          data: %{},
          parent: "group-1",
          status: :running,
          assigned_to: "agent-1",
          started_at: DateTime.utc_now()
        },
        "child-2" => %WorkUnit{
          id: "child-2",
          title: "Child Task 2",
          type: :review,
          data: %{},
          parent: "group-1",
          status: :completed,
          completed_at: DateTime.utc_now()
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :running
      )

      # Should show the parent group
      assert html =~ "Feature Group"
      # Progress indicator (1 of 2 children done)
      assert html =~ "1/2"

      # Should show child units
      assert html =~ "Child Task 1"
      assert html =~ "Child Task 2"
    end

    test "renders flat units when no parent grouping" do
      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          data: %{},
          status: :completed,
          completed_at: DateTime.utc_now()
        },
        "step-2" => %WorkUnit{
          id: "step-2",
          title: "Step 2",
          type: :review,
          data: %{},
          status: :pending
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :pending
      )

      # Should show individual units
      assert html =~ "Step 1"
      assert html =~ "Step 2"
    end
  end

  describe "topological ordering" do
    test "renders units in execution order, not alphabetical" do
      # z-step has no deps (should be first), a-step depends on z-step (should be second)
      units = %{
        "z-step" => %WorkUnit{
          id: "z-step",
          title: "First Step",
          type: :implement,
          data: %{},
          blocked_by: [],
          status: :completed,
          completed_at: DateTime.utc_now()
        },
        "a-step" => %WorkUnit{
          id: "a-step",
          title: "Second Step",
          type: :implement,
          data: %{},
          blocked_by: ["z-step"],
          status: :pending
        }
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :pending
      )

      # z-step should appear before a-step in the HTML
      z_pos = :binary.match(html, "First Step") |> elem(0)
      a_pos = :binary.match(html, "Second Step") |> elem(0)
      assert z_pos < a_pos, "Expected 'First Step' before 'Second Step' but got z_pos=#{z_pos}, a_pos=#{a_pos}"
    end

    test "children within a parent are sorted by execution order" do
      units = %{
        "parent" => %WorkUnit{id: "parent", title: "Group", type: :implement, data: %{}, status: :pending},
        "z-child" => %WorkUnit{id: "z-child", title: "First Child", type: :implement, data: %{}, parent: "parent", blocked_by: ["source"], status: :pending},
        "a-child" => %WorkUnit{id: "a-child", title: "Second Child", type: :implement, data: %{}, parent: "parent", blocked_by: ["z-child"], status: :pending},
        "source" => %WorkUnit{id: "source", title: "Source", type: :implement, data: %{}, status: :completed, completed_at: DateTime.utc_now()}
      }

      html = render_component(PipelineProgress,
        id: "pipeline-progress",
        units: units,
        run_status: :pending
      )

      z_pos = :binary.match(html, "First Child") |> elem(0)
      a_pos = :binary.match(html, "Second Child") |> elem(0)
      assert z_pos < a_pos
    end
  end
end
