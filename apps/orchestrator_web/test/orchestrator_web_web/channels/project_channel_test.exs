defmodule OrchestratorWebWeb.ProjectChannelTest do
  use OrchestratorWebWeb.ChannelCase

  setup do
    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(OrchestratorWebWeb.ProjectChannel, "project:test-project")

    %{socket: socket}
  end

  describe "join" do
    test "sends initial_state on join", %{socket: _socket} do
      assert_push "initial_state", %{beads: [], agents: _}
    end
  end

  describe "ping" do
    test "ping replies with status ok", %{socket: socket} do
      ref = push(socket, "ping", %{})
      assert_reply ref, :ok, %{message: "pong"}
    end
  end

  describe "chat_message" do
    test "accepts chat message and replies ok", %{socket: socket} do
      ref = push(socket, "chat_message", %{"message" => "Hello"})
      assert_reply ref, :ok
    end
  end

  describe "stop_agent" do
    test "returns error for non-existent agent", %{socket: socket} do
      ref = push(socket, "stop_agent", %{"agent_id" => "non-existent"})
      assert_reply ref, :error, %{reason: _}
    end
  end

  describe "broadcasts" do
    test "broadcasts bead_updated events", %{socket: socket} do
      broadcast_from!(socket, "bead_updated", %{bead: %{id: "bd-001", status: "completed"}})
      assert_push "bead_updated", %{bead: %{id: "bd-001"}}
    end
  end
end
