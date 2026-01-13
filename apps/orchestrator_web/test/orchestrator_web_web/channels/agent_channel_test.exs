defmodule OrchestratorWebWeb.AgentChannelTest do
  use OrchestratorWebWeb.ChannelCase

  alias OrchestratorWebWeb.AgentChannel

  setup do
    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(AgentChannel, "agent:agent-123")

    %{socket: socket}
  end

  test "receives agent output broadcasts", %{socket: socket} do
    broadcast_from!(socket, "output", %{line: "Reading file..."})
    assert_push "output", %{line: "Reading file..."}
  end

  test "can send command to agent", %{socket: socket} do
    ref = push(socket, "command", %{"cmd" => "status"})
    assert_reply ref, :ok, _
  end
end
