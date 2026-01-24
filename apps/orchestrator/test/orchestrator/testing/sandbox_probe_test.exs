defmodule Orchestrator.Testing.SandboxProbeTest do
  use ExUnit.Case, async: false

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
end
