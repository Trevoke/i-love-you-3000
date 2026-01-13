defmodule OrchestratorWebWeb.ProjectChannel do
  use OrchestratorWebWeb, :channel

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    {:ok, assign(socket, :project_id, project_id)}
  end

  @impl true
  def handle_in("ping", _payload, socket) do
    {:reply, {:ok, %{message: "pong"}}, socket}
  end

  @impl true
  def handle_in("spawn_agent", _payload, socket) do
    # TODO: integrate with ContainerMgr
    {:reply, {:ok, %{agent_id: "agent-placeholder"}}, socket}
  end

  @impl true
  def handle_in("chat", %{"to" => agent_id, "message" => message}, socket) do
    # TODO: route message to agent
    broadcast!(socket, "chat_sent", %{to: agent_id, message: message})
    {:noreply, socket}
  end
end
