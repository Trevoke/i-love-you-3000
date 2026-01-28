defmodule Orchestrator.PipelineSupervisorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineSupervisor

  describe "start_link/1" do
    test "starts a DynamicSupervisor with given project_id" do
      {:ok, pid} = PipelineSupervisor.start_link(project_id: "test-project")
      assert Process.alive?(pid)

      # Should be a DynamicSupervisor
      assert %{active: 0} = DynamicSupervisor.count_children(pid)

      # Cleanup
      GenServer.stop(pid)
    end
  end

  describe "start_pipeline/2" do
    setup do
      {:ok, sup} = PipelineSupervisor.start_link(project_id: "test-project-#{System.unique_integer([:positive])}")
      on_exit(fn ->
        try do
          if Process.alive?(sup), do: GenServer.stop(sup)
        catch
          :exit, _ -> :ok
        end
      end)
      %{supervisor: sup}
    end

    test "returns {:error, _} when project path doesn't exist", %{supervisor: sup} do
      result = PipelineSupervisor.start_pipeline(sup,
        project_path: "/nonexistent/path",
        design_doc: "test.md"
      )
      assert {:error, _} = result
    end
  end
end
