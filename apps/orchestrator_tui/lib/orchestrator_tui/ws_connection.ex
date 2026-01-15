defmodule OrchestratorTui.WsConnection do
  @moduledoc """
  WebSocket connection to Phoenix backend using websocket_client.
  """

  use GenServer
  require Logger

  @default_host "localhost"
  @default_port 4002
  @heartbeat_interval 30_000

  defstruct [:ws_pid, :owner, :project_id, :connected, :join_ref, :msg_ref, :heartbeat_ref]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  def build_url(opts) do
    host = Keyword.get(opts, :host, @default_host)
    port = Keyword.get(opts, :port, @default_port)
    "ws://#{host}:#{port}/socket/websocket?vsn=2.0.0"
  end

  # GenServer callbacks

  @impl true
  def init(opts) do
    owner = Keyword.fetch!(opts, :owner)
    project_id = Keyword.fetch!(opts, :project_id)

    state = %__MODULE__{
      owner: owner,
      project_id: project_id,
      connected: false,
      join_ref: 1,
      msg_ref: 1
    }

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state) do
    url = build_url(project_id: state.project_id) |> String.to_charlist()

    case :websocket_client.start_link(url, __MODULE__.Handler, self()) do
      {:ok, ws_pid} ->
        {:noreply, %{state | ws_pid: ws_pid}}

      {:error, reason} ->
        send(state.owner, {:ws_error, reason})
        {:noreply, state}
    end
  end

  @impl true
  def handle_call({:send_message, topic, event, payload}, _from, state) do
    if state.connected do
      msg = encode_message(topic, event, payload, state.msg_ref)
      :websocket_client.send(state.ws_pid, {:text, msg})
      {:reply, :ok, %{state | msg_ref: state.msg_ref + 1}}
    else
      {:reply, {:error, :not_connected}, state}
    end
  end

  @impl true
  def handle_cast(:join_channel, state) do
    topic = "project:#{state.project_id}"
    msg = encode_message(topic, "phx_join", %{}, state.join_ref)
    :websocket_client.send(state.ws_pid, {:text, msg})
    {:noreply, %{state | join_ref: state.join_ref + 1}}
  end

  @impl true
  def handle_info({:ws_connected}, state) do
    GenServer.cast(self(), :join_channel)
    {:noreply, state}
  end

  @impl true
  def handle_info({:ws_message, raw}, state) do
    # Phoenix vsn 2.0.0 message format: [join_ref, ref, topic, event, payload]
    case Jason.decode(raw) do
      {:ok, [_join_ref, _ref, _topic, "phx_reply", %{"status" => "ok"}]} ->
        # Start heartbeat timer on successful join
        heartbeat_ref = Process.send_after(self(), :send_heartbeat, @heartbeat_interval)
        send(state.owner, {:connection_status, :connected})
        {:noreply, %{state | connected: true, heartbeat_ref: heartbeat_ref}}

      {:ok, [_join_ref, _ref, "phoenix", "phx_reply", _payload]} ->
        # Heartbeat reply - schedule next heartbeat
        heartbeat_ref = Process.send_after(self(), :send_heartbeat, @heartbeat_interval)
        {:noreply, %{state | heartbeat_ref: heartbeat_ref}}

      {:ok, [_join_ref, _ref, _topic, event, payload]} ->
        send(state.owner, {:channel_message, event, payload})
        {:noreply, state}

      {:error, _} ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info(:send_heartbeat, state) do
    if state.connected and state.ws_pid do
      msg = Jason.encode!([nil, "#{state.msg_ref}", "phoenix", "heartbeat", %{}])
      :websocket_client.send(state.ws_pid, {:text, msg})
      {:noreply, %{state | msg_ref: state.msg_ref + 1}}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:ws_closed, reason}, state) do
    # Cancel heartbeat timer if running
    if state.heartbeat_ref, do: Process.cancel_timer(state.heartbeat_ref)
    send(state.owner, {:connection_status, :disconnected})
    Logger.warning("WebSocket closed: #{inspect(reason)}")
    {:noreply, %{state | connected: false, ws_pid: nil, heartbeat_ref: nil}}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Public API for sending

  def send_message(pid, topic, event, payload) do
    GenServer.call(pid, {:send_message, topic, event, payload})
  end

  # Encoding

  defp encode_message(topic, event, payload, ref) do
    Jason.encode!([nil, "#{ref}", topic, event, payload])
  end
end

defmodule OrchestratorTui.WsConnection.Handler do
  @moduledoc false
  @behaviour :websocket_client

  @impl true
  def init(owner) do
    {:once, owner}
  end

  @impl true
  def onconnect(_req, owner) do
    send(owner, {:ws_connected})
    {:ok, owner}
  end

  @impl true
  def ondisconnect(reason, owner) do
    send(owner, {:ws_closed, reason})
    {:close, :normal, owner}
  end

  @impl true
  def websocket_handle({:text, msg}, _conn, owner) do
    send(owner, {:ws_message, msg})
    {:ok, owner}
  end

  @impl true
  def websocket_handle(_frame, _conn, owner) do
    {:ok, owner}
  end

  @impl true
  def websocket_info(_msg, _conn, owner) do
    {:ok, owner}
  end

  @impl true
  def websocket_terminate(_reason, _conn, _owner) do
    :ok
  end
end
