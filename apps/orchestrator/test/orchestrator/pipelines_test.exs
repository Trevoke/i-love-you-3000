defmodule Orchestrator.PipelinesTest do
  use ExUnit.Case, async: true

  describe "PipelineRegistry" do
    test "PipelineRegistry is started by application" do
      # Registry should be running
      assert Process.whereis(Orchestrator.PipelineRegistry) != nil
    end
  end

  describe "PipelineExecutor registration" do
    setup do
      test_project = Path.join(System.tmp_dir!(), "pipeline_reg_test_#{System.unique_integer([:positive])}")

      File.mkdir_p!(Path.join([test_project, ".i-love-you-3000", "agents"]))
      File.mkdir_p!(Path.join(test_project, "docs/plans"))

      dag = %Orchestrator.DAG{
        nodes: [%Orchestrator.DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}],
        edges: [%Orchestrator.DAG.Edge{from: "step-1", to: nil}]
      }
      Orchestrator.DAG.save(test_project, dag)

      File.write!(
        Path.join([test_project, ".i-love-you-3000", "agents", "test-agent.json"]),
        ~s|{"name": "test-agent", "type": "worker", "skills": []}|
      )

      File.write!(Path.join(test_project, "docs/plans/test-design.md"), "# Test")

      on_exit(fn -> File.rm_rf!(test_project) end)

      %{project_path: test_project}
    end

    test "executor registers itself with PipelineRegistry on init", %{project_path: project_path} do
      {:ok, pid} = Orchestrator.PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md"
      )

      state = Orchestrator.PipelineExecutor.get_state(pid)
      run_id = state.run_id

      # Should be findable via Registry
      assert [{^pid, _}] = Registry.lookup(Orchestrator.PipelineRegistry, run_id)

      GenServer.stop(pid)

      # Wait for process to fully terminate
      ref = Process.monitor(pid)
      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        1000 -> flunk("Process did not terminate")
      end

      # Confirm process is dead
      refute Process.alive?(pid)

      # Give registry time to process the DOWN message
      Process.sleep(10)

      # Should be removed from registry after stop
      assert [] = Registry.lookup(Orchestrator.PipelineRegistry, run_id)
    end
  end
end
