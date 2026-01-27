defmodule OrchestratorWebWeb.PipelineSurvivalTest do
  @moduledoc """
  Integration test verifying that pipelines survive LiveView disconnection.

  This is the key test for the pipeline supervision refactor - it proves that
  pipelines continue running when users close their browser because the
  PipelineExecutor is supervised by PipelineSupervisor (not linked to LiveView).
  """
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup do
    # Use unique project name to avoid conflicts with other tests
    unique_suffix = :rand.uniform(100_000)
    test_base_dir = System.tmp_dir!() |> Path.join("survival_test_#{unique_suffix}")
    project_id = "survival-project-#{unique_suffix}"
    project_dir = Path.join(test_base_dir, project_id)
    beads_dir = Path.join(project_dir, ".beads")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.mkdir_p!(beads_dir)

    # Create DAG
    dag = %Orchestrator.DAG{
      nodes: [%Orchestrator.DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}],
      edges: [%Orchestrator.DAG.Edge{from: "step-1", to: nil}]
    }
    Orchestrator.DAG.save(project_dir, dag)

    # Create agent config
    File.write!(
      Path.join([project_dir, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create design doc
    File.write!(Path.join(project_dir, "docs/plans/test-design.md"), "# Test Design")

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    # Trap exits so killing the LiveView doesn't kill the test process
    Process.flag(:trap_exit, true)

    # Start project supervisor
    {:ok, project_sup} = Orchestrator.ProjectSupervisor.start_link(project_id: project_id, beads_dir: beads_dir)

    on_exit(fn ->
      # Stop the supervisor gracefully if still alive
      # Use try/catch because the process might be shutting down
      try do
        if Process.alive?(project_sup) do
          Supervisor.stop(project_sup, :normal, 1000)
        end
      catch
        :exit, _ -> :ok
      end
      File.rm_rf(test_base_dir)
    end)

    %{project_path: project_dir, project_id: project_id}
  end

  test "pipeline continues running after LiveView disconnects", %{conn: conn, project_path: project_path, project_id: project_id} do
    # Start a pipeline via the API
    {:ok, run_id} = Orchestrator.Pipelines.start(project_path, "docs/plans/test-design.md")

    # Verify pipeline is running
    assert {:ok, pid} = Orchestrator.Pipelines.find(run_id)
    assert Process.alive?(pid)

    # Open LiveView
    {:ok, view, _html} = live(conn, "/projects/#{project_id}/runs/#{run_id}")

    # Get the LiveView pid
    lv_pid = view.pid
    assert Process.alive?(lv_pid)

    # Unlink from the test process before killing the LiveView
    # This prevents the :kill signal from propagating to the test process
    Process.unlink(lv_pid)

    # Kill the LiveView (simulating browser close)
    Process.exit(lv_pid, :kill)
    Process.sleep(50)

    # Verify LiveView is dead
    refute Process.alive?(lv_pid)

    # Verify pipeline is STILL running
    assert {:ok, ^pid} = Orchestrator.Pipelines.find(run_id)
    assert Process.alive?(pid)
  end
end
