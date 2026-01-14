defmodule OrchestratorWebWeb.ProjectChannel do
  use OrchestratorWebWeb, :channel

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    # Store project_id and send initial state
    socket = assign(socket, :project_id, project_id)
    send(self(), :send_initial_state)
    {:ok, socket}
  end

  @impl true
  def handle_info(:send_initial_state, socket) do
    # TODO: Get real beads and agents from backend
    push(socket, "initial_state", %{
      beads: [],
      agents: []
    })
    {:noreply, socket}
  end

  @impl true
  def handle_in("ping", _payload, socket) do
    {:reply, {:ok, %{message: "pong"}}, socket}
  end

  @impl true
  def handle_in("chat_message", %{"message" => message}, socket) do
    _project_id = socket.assigns.project_id

    # TODO: Route to lead agent
    # For now, just echo back
    push(socket, "chat_response", %{
      "content" => "Echo: #{message}"
    })

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("start_swarm", _payload, socket) do
    _project_id = socket.assigns.project_id

    # TODO: Trigger swarm start via SandboxSupervisor
    push(socket, "swarm_started", %{})

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("stop_agent", %{"agent_id" => agent_id}, socket) do
    # TODO: Stop via SandboxSupervisor
    push(socket, "agent_stopped", %{"agent_id" => agent_id})

    {:reply, :ok, socket}
  end

  # Keep backwards compatibility with old spawn_agent
  @impl true
  def handle_in("spawn_agent", _payload, socket) do
    # TODO: integrate with ContainerMgr
    {:reply, {:ok, %{agent_id: "agent-placeholder"}}, socket}
  end

  # Keep backwards compatibility with old chat format
  @impl true
  def handle_in("chat", %{"to" => agent_id, "message" => message}, socket) do
    # TODO: route message to agent
    broadcast!(socket, "chat_sent", %{to: agent_id, message: message})
    {:noreply, socket}
  end
end
