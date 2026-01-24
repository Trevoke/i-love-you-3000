defmodule OrchestratorTest do
  use ExUnit.Case

  describe "start_project/2" do
    setup do
      # Create a temp directory for the test
      tmp_dir =
        Path.join(System.tmp_dir!(), "orchestrator_test_#{System.unique_integer([:positive])}")

      beads_dir = Path.join(tmp_dir, ".beads")
      File.mkdir_p!(beads_dir)

      on_exit(fn ->
        File.rm_rf!(tmp_dir)
      end)

      {:ok, tmp_dir: tmp_dir, beads_dir: beads_dir}
    end

    test "starts a project supervisor", %{tmp_dir: tmp_dir} do
      project_id = "test_project_#{System.unique_integer([:positive])}"

      assert {:ok, pid} = Orchestrator.start_project(project_id, tmp_dir)
      assert is_pid(pid)
    end

    test "can get beads watcher for started project", %{tmp_dir: tmp_dir} do
      project_id = "test_project_#{System.unique_integer([:positive])}"

      {:ok, _pid} = Orchestrator.start_project(project_id, tmp_dir)

      assert {:ok, watcher_pid} = Orchestrator.get_beads_watcher(project_id)
      assert is_pid(watcher_pid)
    end
  end

  describe "get_beads_watcher/1" do
    test "returns error for non-existent project" do
      assert {:error, :not_found} = Orchestrator.get_beads_watcher("non_existent_project")
    end
  end
end
