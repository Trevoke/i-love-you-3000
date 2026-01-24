defmodule Orchestrator.Integration.LeadAgentTest do
  @moduledoc """
  Integration test for lead agent chat flow.
  Requires Docker Desktop running with sandbox support.

  Run with: mix test --include integration
  """
  use ExUnit.Case, async: false

  alias Orchestrator.SandboxSupervisor

  @moduletag :integration
  @moduletag timeout: 120_000

  setup do
    # Start a fresh SandboxSupervisor for this test
    {:ok, supervisor} =
      SandboxSupervisor.start_link(
        name: nil,
        runner: Orchestrator.Sandbox.PortRunner,
        pubsub: nil
      )

    on_exit(fn ->
      # Cleanup: stop all containers only if supervisor is still alive
      if Process.alive?(supervisor) do
        for container <- SandboxSupervisor.list_containers(supervisor) do
          SandboxSupervisor.stop_container(supervisor, container.id)
        end

        GenServer.stop(supervisor)
      end
    end)

    %{supervisor: supervisor}
  end

  @tag :integration
  test "spawns lead agent and tracks container", %{supervisor: supervisor} do
    # Use project directory as workspace (should be shared in Docker)
    codebase_path = Path.expand("~") |> Path.join("src/projects/i-love-you-3000")

    {:ok, container} =
      SandboxSupervisor.spawn_lead(supervisor,
        project_id: "integration-test",
        codebase_path: codebase_path,
        initial_message: "Say exactly: INTEGRATION_TEST_SUCCESS",
        env: []
      )

    assert container.id != nil
    assert container.type == :lead
    assert container.status == :running

    # Wait briefly for output
    Process.sleep(5_000)

    # Verify container is still tracked
    {:ok, updated} = SandboxSupervisor.get_container(supervisor, container.id)
    assert updated.id == container.id

    # Stop the container
    assert :ok = SandboxSupervisor.stop_container(supervisor, container.id)
  end

  @tag :integration
  test "spawns lead agent with PTY and receives command structure", %{supervisor: supervisor} do
    # This test validates the PTY spawn works even if auth fails
    codebase_path = Path.expand("~") |> Path.join("src/projects/i-love-you-3000")

    result =
      SandboxSupervisor.spawn_lead(supervisor,
        project_id: "integration-test-2",
        codebase_path: codebase_path,
        initial_message: "Hello",
        env: []
      )

    # Should succeed in spawning (even if Claude auth fails later)
    assert {:ok, container} = result
    assert container.type == :lead

    # Cleanup
    SandboxSupervisor.stop_container(supervisor, container.id)
  end
end
