defmodule Orchestrator.ProjectImageBuilderTest do
  use ExUnit.Case, async: false

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.SandboxSupervisor

  setup do
    test_dir = Path.join(System.tmp_dir!(), "proj_builder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, project_name: "test-proj-#{System.unique_integer([:positive])}"}
  end

  describe "build_with_retry/4" do
    test "module and function exist" do
      # Verify the module exists and exports build_with_retry/4
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 4)
    end
  end

  describe "spawn_and_wait_for_agent/3" do
    setup %{project_path: project_path} do
      # Start a supervisor with MockRunner for testing
      {:ok, sup} = SandboxSupervisor.start_link(
        name: nil,
        runner: Orchestrator.Sandbox.MockRunner
      )
      on_exit(fn -> if Process.alive?(sup), do: GenServer.stop(sup) end)
      %{supervisor: sup, project_path: project_path}
    end

    test "spawns image builder agent and returns :ok on success", %{supervisor: sup, project_path: project_path} do
      # Spawn a task to run spawn_and_wait_for_agent which will poll for completion
      task = Task.async(fn ->
        ProjectImageBuilder.spawn_and_wait_for_agent(
          sup,
          project_path,
          "Write a test Dockerfile"
        )
      end)

      # Give it time to spawn the container
      Process.sleep(100)

      # Verify container was created
      containers = SandboxSupervisor.list_containers(sup)
      assert length(containers) == 1
      [container] = containers
      assert container.type == :image_builder
      assert container.acceptance_criteria == "Write a test Dockerfile"

      # Simulate successful termination by updating the container state
      # This mimics what handle_info(:pty_exit, ...) does
      state = :sys.get_state(sup)
      terminated_container = %{container | status: :terminated, terminated_reason: {:exit, 0}}
      new_containers = Map.put(state.containers, container.id, terminated_container)
      :sys.replace_state(sup, fn s -> %{s | containers: new_containers} end)

      # Wait for the task to complete
      result = Task.await(task, 5000)
      assert result == :ok
    end

    test "returns error when agent fails", %{supervisor: sup, project_path: project_path} do
      task = Task.async(fn ->
        ProjectImageBuilder.spawn_and_wait_for_agent(
          sup,
          project_path,
          "Write a test Dockerfile"
        )
      end)

      # Give it time to spawn the container
      Process.sleep(100)

      # Simulate failed termination
      [container] = SandboxSupervisor.list_containers(sup)
      state = :sys.get_state(sup)
      terminated_container = %{container | status: :terminated, terminated_reason: {:exit, 1}}
      new_containers = Map.put(state.containers, container.id, terminated_container)
      :sys.replace_state(sup, fn s -> %{s | containers: new_containers} end)

      result = Task.await(task, 5000)
      assert result == {:error, {:agent_failed, {:exit, 1}}}
    end

    test "returns error on timeout", %{supervisor: sup, project_path: project_path} do
      # Use a very short timeout to test timeout behavior
      result = ProjectImageBuilder.spawn_and_wait_for_agent(
        sup,
        project_path,
        "Write a test Dockerfile",
        timeout: 50
      )

      # Container stays in :running state, so it should timeout
      assert result == {:error, :timeout}
    end
  end
end
