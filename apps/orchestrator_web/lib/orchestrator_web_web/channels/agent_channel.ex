defmodule OrchestratorWebWeb.AgentChannel do
  use OrchestratorWebWeb, :channel

  @impl true
  def join("agent:" <> agent_id, _payload, socket) do
    {:ok, assign(socket, :agent_id, agent_id)}
  end

  @impl true
  def handle_in("command", %{"cmd" => cmd}, socket) do
    # TODO: route command to agent container
    {:reply, {:ok, %{status: "command_received", cmd: cmd}}, socket}
  end
end
