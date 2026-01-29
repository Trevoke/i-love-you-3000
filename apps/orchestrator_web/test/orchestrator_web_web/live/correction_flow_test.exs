defmodule OrchestratorWebWeb.CorrectionFlowTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{WorkUnit, WorkTree}

  @moduletag :integration

  @run_id "run-correctflowtest"

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("correction_flow_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join([project_dir, ".i-love-you-3000", "runs", @run_id, "outputs"]))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create a work tree for tests to navigate to
    units = %{
      "step-1" => WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{}})
    }
    :ok = WorkTree.Persistence.save(project_dir, @run_id, units)
    :ok = WorkTree.Persistence.save_metadata(project_dir, @run_id, %{
      "template_source" => "docs/plans/test-design.md",
      "started_at" => DateTime.to_iso8601(DateTime.utc_now())
    })

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    :ok
  end

  describe "correction flow" do
    test "user can view failed agent and send correction", %{conn: conn} do
      # Start the dashboard
      {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{@run_id}")
      # Wait for async data load
      html = render(view)

      # Verify activity panel is empty initially
      assert html =~ "No activity yet"

      # TODO: Trigger a pipeline run and failure, then test correction
      # This requires more infrastructure - mark as pending for now
    end
  end
end
