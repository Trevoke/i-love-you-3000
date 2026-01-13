defmodule OrchestratorWebWeb.ProjectChannelTest do
  use OrchestratorWebWeb.ChannelCase

  alias OrchestratorWebWeb.ProjectChannel

  setup do
    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{some: :assign})
      |> subscribe_and_join(ProjectChannel, "project:test-project")

    %{socket: socket}
  end

  test "ping replies with status ok", %{socket: socket} do
    ref = push(socket, "ping", %{})
    assert_reply ref, :ok, %{message: "pong"}
  end

  test "broadcasts bead_updated events", %{socket: socket} do
    broadcast_from!(socket, "bead_updated", %{bead: %{id: "bd-001", status: "completed"}})
    assert_push "bead_updated", %{bead: %{id: "bd-001"}}
  end
end
