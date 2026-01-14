defmodule OrchestratorTui.Connection do
  @moduledoc """
  Manages WebSocket connection to orchestrator backend.
  Dispatches received messages to the TUI app.
  """

  use GenServer
  require Logger

  alias OrchestratorTui.WsClient

  defstruct [:socket, :project_id, :app_pid, :connected, :ws_pid]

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

    # TODO: Actually establish WebSocket connection
    # For now, simulate connection
    Process.send_after(self(), :connection_established, 500)

    {:noreply, %{state | project_id: project_id}}
  end

  @impl true
  def handle_cast({:send_chat, message}, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "chat_message", %{
        message: message
      })
      Logger.debug("Sending chat: #{msg}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast(:start_swarm, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "start_swarm", %{})
      Logger.debug("Starting swarm: #{msg}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast({:stop_agent, agent_id}, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "stop_agent", %{
        agent_id: agent_id
      })
      Logger.debug("Stopping agent: #{msg}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast(:spawn_agent, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "spawn_agent", %{})
      Logger.debug("Spawning agent: #{msg}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_info(:connection_established, state) do
    if state.app_pid do
      send(state.app_pid, {:connection_status, :connected})
    end
    {:noreply, %{state | connected: true}}
  end

  @impl true
  def handle_info({:websocket, raw_message}, state) do
    case WsClient.decode_message(raw_message) do
      {:ok, msg} ->
        handle_channel_message(msg, state)

      {:error, reason} ->
        Logger.warning("Failed to decode message: #{inspect(reason)}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  defp handle_channel_message(%{event: "initial_state", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:initial_state, payload})
    end
    state
  end

  defp handle_channel_message(%{event: "chat_response", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:chat_response, payload["content"]})
    end
    state
  end

  defp handle_channel_message(%{event: "agent_output", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_output, payload})
    end
    state
  end

  defp handle_channel_message(%{event: "bead_updated", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:beads_updated, [payload]})
    end
    state
  end

  defp handle_channel_message(%{event: "agent_spawned", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_spawned, payload})
    end
    state
  end

  defp handle_channel_message(%{event: "agent_stopped", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_stopped, payload})
    end
    state
  end

  defp handle_channel_message(_msg, state) do
    state
  end
end
