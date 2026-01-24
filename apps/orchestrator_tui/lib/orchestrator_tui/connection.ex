defmodule OrchestratorTui.Connection do
  @moduledoc """
  Manages WebSocket connection to orchestrator backend.
  Dispatches received messages to the TUI app.
  """

  use GenServer
  require Logger

  alias OrchestratorTui.WsConnection

  defstruct [:ws_pid, :project_id, :app_pid, :connected]

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def connect(project_path) do
    GenServer.cast(__MODULE__, {:connect, project_path})
  end

  def send_chat(message) do
    GenServer.cast(__MODULE__, {:send_chat, message})
  end

  def start_swarm do
    GenServer.cast(__MODULE__, :start_swarm)
  end

  def stop_agent(agent_id) do
    GenServer.cast(__MODULE__, {:stop_agent, agent_id})
  end

  def spawn_agent do
    GenServer.cast(__MODULE__, :spawn_agent)
  end

  def set_app_pid(pid) do
    GenServer.cast(__MODULE__, {:set_app_pid, pid})
  end

  @impl true
  def init(opts) do
    app_pid = Keyword.get(opts, :app_pid)

    state = %__MODULE__{
      app_pid: app_pid,
      connected: false
    }

    {:ok, state}
  end

  @impl true
  def handle_cast({:connect, project_path}, state) do
    project_id = Path.basename(project_path)

    # Notify app we're connecting
    if state.app_pid do
      send(state.app_pid, {:connection_status, :connecting})
    end

    # Start WebSocket connection
    case WsConnection.start_link(owner: self(), project_id: project_id) do
      {:ok, ws_pid} ->
        {:noreply, %{state | project_id: project_id, ws_pid: ws_pid}}

      {:error, reason} ->
        Logger.error("Failed to connect: #{inspect(reason)}")

        if state.app_pid do
          send(state.app_pid, {:connection_status, :disconnected})
        end

        {:noreply, %{state | project_id: project_id}}
    end
  end

  @impl true
  def handle_cast({:send_chat, message}, state) do
    if state.connected and state.ws_pid do
      topic = "project:#{state.project_id}"
      WsConnection.send_message(state.ws_pid, topic, "chat_message", %{message: message})
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast(:start_swarm, state) do
    if state.connected and state.ws_pid do
      topic = "project:#{state.project_id}"
      WsConnection.send_message(state.ws_pid, topic, "start_swarm", %{})
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast({:stop_agent, agent_id}, state) do
    if state.connected and state.ws_pid do
      topic = "project:#{state.project_id}"
      WsConnection.send_message(state.ws_pid, topic, "stop_agent", %{agent_id: agent_id})
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast(:spawn_agent, state) do
    if state.connected and state.ws_pid do
      topic = "project:#{state.project_id}"
      WsConnection.send_message(state.ws_pid, topic, "spawn_agent", %{})
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast({:set_app_pid, pid}, state) do
    {:noreply, %{state | app_pid: pid}}
  end

  @impl true
  def handle_info({:connection_status, status}, state) do
    if state.app_pid do
      send(state.app_pid, {:connection_status, status})
    end

    connected = status == :connected
    {:noreply, %{state | connected: connected}}
  end

  @impl true
  def handle_info({:channel_message, event, payload}, state) do
    handle_channel_event(event, payload, state)
    {:noreply, state}
  end

  @impl true
  def handle_info({:ws_error, reason}, state) do
    Logger.error("WebSocket error: #{inspect(reason)}")

    if state.app_pid do
      send(state.app_pid, {:connection_status, :disconnected})
    end

    {:noreply, %{state | connected: false}}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  defp handle_channel_event("initial_state", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:initial_state, payload})
    end
  end

  defp handle_channel_event("chat_response", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:chat_response, payload["content"]})
    end
  end

  defp handle_channel_event("agent_output", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_output, payload})
    end
  end

  defp handle_channel_event("bead_updated", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:beads_updated, [payload]})
    end
  end

  defp handle_channel_event("agent_spawned", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_spawned, payload})
    end
  end

  defp handle_channel_event("agent_stopped", payload, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_stopped, payload})
    end
  end

  defp handle_channel_event(_event, _payload, _state) do
    :ok
  end
end
