defmodule OrchestratorTui.Connection do
  @moduledoc """
  Manages WebSocket connection to orchestrator backend.
  Dispatches received messages to the TUI app.
  """

  use GenServer
  require Logger

  alias OrchestratorTui.WsClient

  defstruct [:socket, :project_id, :app_pid, :connected]

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def send_chat(message) do
    GenServer.cast(__MODULE__, {:send_chat, message})
  end

  def spawn_agent do
    GenServer.cast(__MODULE__, :spawn_agent)
  end

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    app_pid = Keyword.get(opts, :app_pid, self())

    state = %__MODULE__{
      project_id: project_id,
      app_pid: app_pid,
      connected: false
    }

    # Connection would be established here in production
    # For now, we just initialize the state
    {:ok, state}
  end

  @impl true
  def handle_cast({:send_chat, message}, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "chat", %{
        to: "lead",
        message: message
      })
      # Would send via WebSocket here
      Logger.debug("Would send: #{msg}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast(:spawn_agent, state) do
    if state.connected do
      msg = WsClient.encode_message("project:#{state.project_id}", "spawn_agent", %{})
      Logger.debug("Would send: #{msg}")
    end
    {:noreply, state}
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

  defp handle_channel_message(%{event: "bead_updated", payload: payload}, state) do
    send(state.app_pid, {:beads_updated, [payload]})
    state
  end

  defp handle_channel_message(%{event: "agent_spawned", payload: payload}, state) do
    send(state.app_pid, {:agent_spawned, payload})
    state
  end

  defp handle_channel_message(%{event: "agent_output", payload: payload}, state) do
    send(state.app_pid, {:agent_output, payload})
    state
  end

  defp handle_channel_message(_msg, state) do
    state
  end
end
