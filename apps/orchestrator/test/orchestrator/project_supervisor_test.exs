defmodule Orchestrator.ProjectSupervisorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ProjectSupervisor

  setup do
    project_id = "test-project-#{System.unique_integer([:positive])}"
    beads_dir = Path.join(System.tmp_dir!(), "beads_#{project_id}")
    File.mkdir_p!(beads_dir)

    on_exit(fn -> File.rm_rf!(beads_dir) end)

    %{project_id: project_id, beads_dir: beads_dir}
  end

  describe "init/1" do
    test "starts PipelineSupervisor as child", %{project_id: project_id, beads_dir: beads_dir} do
      {:ok, sup} = ProjectSupervisor.start_link(project_id: project_id, beads_dir: beads_dir)

      # PipelineSupervisor should be findable via Registry
      assert [{pid, _}] = Registry.lookup(
        Orchestrator.ProjectRegistry,
        {project_id, :pipeline_supervisor}
      )
      assert Process.alive?(pid)

      Supervisor.stop(sup)
    end
  end
end
