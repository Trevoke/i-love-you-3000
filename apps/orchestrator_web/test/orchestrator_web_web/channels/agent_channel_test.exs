defmodule OrchestratorWebWeb.AgentChannelTest do
  use OrchestratorWebWeb.ChannelCase

  alias OrchestratorWebWeb.AgentChannel
  alias Orchestrator.SandboxSupervisor

  setup do
    # Spawn a lead container to get a valid agent_id
    {:ok, container} =
      SandboxSupervisor.spawn_lead(
        Orchestrator.SandboxSupervisor,
        project_id: "test-project",
        codebase_path: "/tmp/test",
        initial_message: "Test message"
      )

    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(AgentChannel, "agent:#{container.id}")

    on_exit(fn ->
      SandboxSupervisor.stop_container(Orchestrator.SandboxSupervisor, container.id)
    end)

    %{socket: socket, container: container}
  end

  test "receives agent output broadcasts", %{socket: socket} do
    broadcast_from!(socket, "output", %{line: "Reading file..."})
    assert_push "output", %{line: "Reading file..."}
  end

  test "can send command to agent", %{socket: socket} do
    ref = push(socket, "command", %{"cmd" => "status"})
    assert_reply ref, :ok, %{status: "command_sent"}
  end

  test "returns error for nonexistent agent" do
    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(AgentChannel, "agent:nonexistent-id")

    ref = push(socket, "command", %{"cmd" => "status"})
    assert_reply ref, :error, %{reason: ":not_found"}
  end
end
