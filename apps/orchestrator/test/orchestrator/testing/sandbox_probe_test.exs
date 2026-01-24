# apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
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
end
