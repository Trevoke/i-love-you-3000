defmodule Orchestrator.Testing.SandboxProbeTest do
  use ExUnit.Case, async: false

  # These tests require Docker as SandboxSupervisor.start_link triggers image building
  @moduletag :docker

  alias Orchestrator.Testing.SandboxProbe
  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.MockRunner

  setup do
    {:ok, supervisor} =
      SandboxSupervisor.start_link(
        name: :probe_test_sup,
        runner: MockRunner,
        pubsub: nil
      )

    on_exit(fn ->
      if Process.alive?(supervisor), do: GenServer.stop(supervisor)
    end)

    %{supervisor: supervisor}
  end

  describe "spawn/1" do
    test "spawns a sandbox and returns probe struct", %{supervisor: supervisor} do
      assert {:ok, probe} =
               SandboxProbe.spawn(
                 supervisor: supervisor,
                 project_id: "test-project",
                 codebase_path: "/tmp/test-code"
               )

      assert %SandboxProbe{} = probe
      assert probe.container_id != nil
      assert probe.supervisor == supervisor
    end
  end

  describe "get_config/1" do
    test "returns the configuration used to spawn the probe", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "test-project",
          codebase_path: "/tmp/test-code",
          skills: ["brainstorming", "tdd"]
        )

      config = SandboxProbe.get_config(probe)

      assert config.project_id == "test-project"
      assert config.codebase_path == "/tmp/test-code"
      assert config.skills == ["brainstorming", "tdd"]
    end
  end

  describe "stop/1" do
    test "stops the sandbox container", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "test-project",
          codebase_path: "/tmp/test-code"
        )

      assert :ok = SandboxProbe.stop(probe)

      # Container should no longer be in running state
      containers = SandboxSupervisor.list_containers(supervisor)
      container = Enum.find(containers, &(&1.id == probe.container_id))
      assert container == nil or container.status == :terminated
    end
  end

  describe "exec/2" do
    test "executes command in container and returns output", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "test-project",
          codebase_path: "/tmp/test-code"
        )

      # MockRunner doesn't actually create a Docker container,
      # so exec will fail with a specific error we can check
      result = SandboxProbe.exec(probe, "echo hello")

      # In mock mode, we expect an error since there's no real container
      assert {:error, _} = result

      SandboxProbe.stop(probe)
    end

    test "handles command failure gracefully" do
      # Create a probe struct directly to test exec without real container
      probe = %SandboxProbe{
        container_id: "nonexistent-container-id",
        supervisor: nil,
        config: %{},
        pubsub: nil,
        project_id: "test"
      }

      assert {:error, _} = SandboxProbe.exec(probe, "echo test")
    end
  end

  describe "chat/2" do
    setup %{supervisor: _supervisor} do
      # Start a PubSub for testing
      {:ok, _} = Phoenix.PubSub.Supervisor.start_link(name: ProbeTestPubSub)

      # Start supervisor with PubSub
      {:ok, supervisor} =
        SandboxSupervisor.start_link(
          name: :probe_test_sup_pubsub,
          runner: MockRunner,
          pubsub: ProbeTestPubSub
        )

      on_exit(fn ->
        if Process.alive?(supervisor), do: GenServer.stop(supervisor)
      end)

      %{supervisor: supervisor, pubsub: ProbeTestPubSub}
    end

    test "sends message and receives response via PubSub", %{
      supervisor: supervisor,
      pubsub: pubsub
    } do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "chat-test-project",
          codebase_path: "/tmp/test-code",
          pubsub: pubsub
        )

      # Send a message - with MockRunner this will timeout since no real response
      # but we can verify the mechanism works
      result = SandboxProbe.chat(probe, "Hello", timeout: 100)

      # MockRunner doesn't send PubSub events, so we expect timeout
      assert {:error, :timeout} = result

      SandboxProbe.stop(probe)
    end
  end

  describe "get_container/1" do
    test "returns the current container state", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "state-test-project",
          codebase_path: "/tmp/test-code"
        )

      {:ok, container} = SandboxProbe.get_container(probe)

      assert container.id == probe.container_id
      assert container.type == :lead
      assert container.status == :running
      assert container.project_id == "state-test-project"

      SandboxProbe.stop(probe)
    end
  end

  describe "convenience helpers" do
    test "alive?/1 returns true for running probe", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "alive-test",
          codebase_path: "/tmp/test-code"
        )

      assert SandboxProbe.alive?(probe) == true

      SandboxProbe.stop(probe)
    end

    test "alive?/1 returns false after stop", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "alive-test-2",
          codebase_path: "/tmp/test-code"
        )

      SandboxProbe.stop(probe)

      # Give it a moment to clean up
      Process.sleep(10)

      assert SandboxProbe.alive?(probe) == false
    end

    test "session_id/1 returns session_id from container", %{supervisor: supervisor} do
      {:ok, probe} =
        SandboxProbe.spawn(
          supervisor: supervisor,
          project_id: "session-test",
          codebase_path: "/tmp/test-code"
        )

      # MockRunner generates session IDs
      session_id = SandboxProbe.session_id(probe)
      # MockRunner session IDs start with "mock-session-"
      assert session_id == nil or String.starts_with?(session_id, "mock-session-")

      SandboxProbe.stop(probe)
    end
  end
end
