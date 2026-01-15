# End-to-End Connection Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Connect TUI to backend via WebSocket so chat messages spawn real Docker sandboxes.

**Architecture:** TUI uses `websocket_client` library to connect to Phoenix socket at `/socket/websocket`. ProjectChannel receives messages and delegates to SandboxSupervisor which spawns PortRunner instances. Config switches from MockRunner to PortRunner.

**Tech Stack:** websocket_client (Erlang), Phoenix Channels, Erlang ports for Docker

---

## Task 1: WebSocket Client GenServer

**Files:**
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/ws_connection.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui/ws_connection_test.exs`

**Context:** The `websocket_client` library is already a dependency. It's an Erlang library that calls back into a handler module. We'll wrap it in a GenServer for Elixir-friendly API.

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorTui.WsConnectionTest do
  use ExUnit.Case, async: false

  alias OrchestratorTui.WsConnection

  describe "build_url/1" do
    test "builds websocket URL with defaults" do
      url = WsConnection.build_url(project_id: "my-project")
      assert url == "ws://localhost:4000/socket/websocket?vsn=2.0.0"
    end

    test "builds websocket URL with custom host/port" do
      url = WsConnection.build_url(project_id: "test", host: "example.com", port: 8080)
      assert url == "ws://example.com:8080/socket/websocket?vsn=2.0.0"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/ws_connection_test.exs --trace`
Expected: FAIL with "module WsConnection is not available"

**Step 3: Write minimal implementation**

```elixir
defmodule OrchestratorTui.WsConnection do
  @moduledoc """
  WebSocket connection to Phoenix backend using websocket_client.
  """

  use GenServer
  require Logger

  @default_host "localhost"
  @default_port 4000

  defstruct [:ws_pid, :owner, :project_id, :connected, :join_ref, :msg_ref]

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
    case Jason.decode(raw) do
      {:ok, %{"event" => "phx_reply", "payload" => %{"status" => "ok"}}} ->
        send(state.owner, {:connection_status, :connected})
        {:noreply, %{state | connected: true}}

      {:ok, %{"event" => event, "payload" => payload}} ->
        send(state.owner, {:channel_message, event, payload})
        {:noreply, state}

      {:error, _} ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:ws_closed, reason}, state) do
    send(state.owner, {:connection_status, :disconnected})
    Logger.warning("WebSocket closed: #{inspect(reason)}")
    {:noreply, %{state | connected: false, ws_pid: nil}}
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
```

**Step 4: Write the Handler module**

Add to the same file:

```elixir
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
```

**Step 5: Run test to verify it passes**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/ws_connection_test.exs --trace`
Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ws_connection.ex
git add apps/orchestrator_tui/test/orchestrator_tui/ws_connection_test.exs
git commit -m "feat(tui): add WebSocket connection GenServer using websocket_client"
```

---

## Task 2: Wire Connection Module to WsConnection

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui/connection_test.exs`

**Context:** Replace the stub `Process.send_after` with actual WsConnection usage. The Connection module is the public API; WsConnection is the WebSocket implementation detail.

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorTui.ConnectionTest do
  use ExUnit.Case, async: false

  alias OrchestratorTui.Connection

  # These tests verify Connection delegates to WsConnection
  # Full integration tested manually with Phoenix running

  describe "init" do
    test "starts with disconnected state" do
      {:ok, pid} = Connection.start_link(app_pid: self())
      state = :sys.get_state(pid)
      assert state.connected == false
      GenServer.stop(pid)
    end
  end
end
```

**Step 2: Run test to verify current behavior**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/connection_test.exs --trace`
Expected: PASS (existing code already initializes as disconnected)

**Step 3: Rewrite Connection module**

Replace `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`:

```elixir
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
```

**Step 4: Run tests**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/connection_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/connection.ex
git add apps/orchestrator_tui/test/orchestrator_tui/connection_test.exs
git commit -m "feat(tui): wire Connection to WsConnection for real WebSocket"
```

---

## Task 3: Wire ProjectChannel to SandboxSupervisor

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs`

**Context:** ProjectChannel currently has TODO stubs. It should call SandboxSupervisor to spawn lead agents for chat and route messages to them.

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWebWeb.ProjectChannelTest do
  use OrchestratorWebWeb.ChannelCase

  alias Orchestrator.SandboxSupervisor

  setup do
    # Get the supervisor that was started by the orchestrator app
    supervisor = Orchestrator.SandboxSupervisor

    {:ok, _, socket} =
      OrchestratorWebWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(OrchestratorWebWeb.ProjectChannel, "project:test-project")

    %{socket: socket, supervisor: supervisor}
  end

  describe "join" do
    test "sends initial_state on join", %{socket: _socket} do
      assert_push "initial_state", %{beads: [], agents: []}
    end
  end

  describe "chat_message" do
    test "spawns lead agent and sends response", %{socket: socket} do
      ref = push(socket, "chat_message", %{"message" => "Hello"})

      # Should get an OK reply
      assert_reply ref, :ok

      # Should eventually get a chat_response (from mock runner)
      # Note: In real impl this would come from the sandbox output
    end
  end
end
```

**Step 2: Run test to verify current behavior**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs --trace`
Expected: May pass or fail depending on setup - establishes baseline

**Step 3: Update ProjectChannel**

Replace `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex`:

```elixir
defmodule OrchestratorWebWeb.ProjectChannel do
  use OrchestratorWebWeb, :channel

  require Logger

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    socket =
      socket
      |> assign(:project_id, project_id)
      |> assign(:lead_container_id, nil)

    send(self(), :send_initial_state)
    {:ok, socket}
  end

  @impl true
  def handle_info(:send_initial_state, socket) do
    # Get current containers for this project
    containers = Orchestrator.SandboxSupervisor.list_containers(Orchestrator.SandboxSupervisor)

    project_containers =
      containers
      |> Enum.filter(&(&1.project_id == socket.assigns.project_id))

    agents =
      Enum.map(project_containers, fn c ->
        %{
          id: c.id,
          type: to_string(c.type),
          status: to_string(c.status)
        }
      end)

    # TODO: Get beads from BeadsWatcher when integrated
    push(socket, "initial_state", %{beads: [], agents: agents})
    {:noreply, socket}
  end

  @impl true
  def handle_in("ping", _payload, socket) do
    {:reply, {:ok, %{message: "pong"}}, socket}
  end

  @impl true
  def handle_in("chat_message", %{"message" => message}, socket) do
    project_id = socket.assigns.project_id

    # Spawn or reuse lead agent
    socket =
      case socket.assigns.lead_container_id do
        nil ->
          # Spawn new lead agent
          case spawn_lead_agent(project_id, message) do
            {:ok, container} ->
              Logger.info("Spawned lead agent #{container.id} for project #{project_id}")
              assign(socket, :lead_container_id, container.id)

            {:error, reason} ->
              Logger.error("Failed to spawn lead: #{inspect(reason)}")
              push(socket, "error", %{message: "Failed to spawn agent: #{inspect(reason)}"})
              socket
          end

        container_id ->
          # Send to existing lead
          case Orchestrator.SandboxSupervisor.send_to_lead(
                 Orchestrator.SandboxSupervisor,
                 container_id,
                 message
               ) do
            :ok ->
              socket

            {:error, :not_found} ->
              # Lead died, spawn new one
              case spawn_lead_agent(project_id, message) do
                {:ok, container} ->
                  assign(socket, :lead_container_id, container.id)

                {:error, _} ->
                  socket
              end
          end
      end

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("start_swarm", _payload, socket) do
    # TODO: Implement swarm start - spawn multiple workers for beads
    push(socket, "swarm_started", %{})
    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("stop_agent", %{"agent_id" => agent_id}, socket) do
    case Orchestrator.SandboxSupervisor.stop_container(Orchestrator.SandboxSupervisor, agent_id) do
      :ok ->
        push(socket, "agent_stopped", %{"agent_id" => agent_id})

        # Clear lead if it was the lead
        socket =
          if socket.assigns.lead_container_id == agent_id do
            assign(socket, :lead_container_id, nil)
          else
            socket
          end

        {:reply, :ok, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end

  @impl true
  def handle_in("spawn_agent", _payload, socket) do
    project_id = socket.assigns.project_id

    case spawn_worker_agent(project_id) do
      {:ok, container} ->
        push(socket, "agent_spawned", %{agent_id: container.id, type: "worker"})
        {:reply, {:ok, %{agent_id: container.id}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end

  # Backwards compatibility
  @impl true
  def handle_in("chat", %{"to" => agent_id, "message" => message}, socket) do
    case Orchestrator.SandboxSupervisor.send_to_lead(
           Orchestrator.SandboxSupervisor,
           agent_id,
           message
         ) do
      :ok ->
        broadcast!(socket, "chat_sent", %{to: agent_id, message: message})

      {:error, _} ->
        :ok
    end

    {:noreply, socket}
  end

  # Private helpers

  defp spawn_lead_agent(project_id, initial_message) do
    Orchestrator.SandboxSupervisor.spawn_lead(
      Orchestrator.SandboxSupervisor,
      project_id: project_id,
      codebase_path: get_codebase_path(project_id),
      initial_message: initial_message,
      env: []
    )
  end

  defp spawn_worker_agent(project_id) do
    Orchestrator.SandboxSupervisor.spawn_worker(
      Orchestrator.SandboxSupervisor,
      project_id: project_id,
      codebase_path: get_codebase_path(project_id),
      bead_id: "manual-#{System.unique_integer([:positive])}",
      bead_title: "Manual spawn",
      env: []
    )
  end

  defp get_codebase_path(project_id) do
    # For now, assume project_id is the directory name under a base path
    # TODO: Make this configurable or look up from a project registry
    Path.expand("~/src/projects/#{project_id}")
  end
end
```

**Step 4: Run tests**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex
git add apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs
git commit -m "feat(web): wire ProjectChannel to SandboxSupervisor for real agent spawning"
```

---

## Task 4: Configure PortRunner for Development

**Files:**
- Modify: `config/dev.exs`
- Modify: `config/config.exs`

**Context:** By default, orchestrator uses MockRunner. For development we want PortRunner (real Docker). Keep MockRunner for tests.

**Step 1: Add config for dev**

Add to `config/dev.exs`:

```elixir
# Use real Docker sandbox runner in development
config :orchestrator, :sandbox_runner, Orchestrator.Sandbox.PortRunner
```

**Step 2: Verify test config uses mock**

Check `config/test.exs` - if not present, add:

```elixir
# Use mock runner in tests
config :orchestrator, :sandbox_runner, Orchestrator.Sandbox.MockRunner
```

**Step 3: Run tests to verify mock is used**

Run: `mix test`
Expected: All tests pass (using MockRunner)

**Step 4: Commit**

```bash
git add config/dev.exs config/test.exs
git commit -m "config: use PortRunner in dev, MockRunner in test"
```

---

## Task 5: Add Sandbox Output Streaming to Channel

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex`

**Context:** When PortRunner streams output from Docker, we need to route it back through the channel to the TUI. This requires the channel process to receive output messages.

**Step 1: Update SandboxSupervisor to accept callback**

Add a `subscribe` option to spawn functions. When output is received, call the callback.

Modify `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`:

Add to `spawn_lead/2`:

```elixir
def spawn_lead(server, opts) do
  GenServer.call(server, {:spawn_lead, opts})
end
```

Update `handle_call({:spawn_lead, opts}, from, state)`:

```elixir
@impl true
def handle_call({:spawn_lead, opts}, {caller, _}, state) do
  container = Container.new(
    project_id: Keyword.fetch!(opts, :project_id),
    codebase_path: Keyword.fetch!(opts, :codebase_path),
    type: :lead
  )

  run_opts = %{
    prompt: Keyword.fetch!(opts, :initial_message),
    codebase_path: container.codebase_path,
    image: nil,
    resume_session: Keyword.get(opts, :resume_session),
    env: Keyword.get(opts, :env, [])
  }

  case state.runner.start(run_opts) do
    {:ok, ref} ->
      {:ok, started} = Container.start(container, ref_to_id(ref))

      # Store the caller so we can route output back
      new_state = %{state |
        containers: Map.put(state.containers, container.id, started),
        sandbox_refs: Map.put(state.sandbox_refs, container.id, ref),
        subscribers: Map.put(state.subscribers || %{}, container.id, caller)
      }

      {:reply, {:ok, started}, new_state}

    {:error, reason} ->
      {:reply, {:error, reason}, state}
  end
end
```

Add `subscribers` to the struct:

```elixir
defstruct [:runner, containers: %{}, sandbox_refs: %{}, subscribers: %{}]
```

**Step 2: Handle port output and route to subscribers**

For PortRunner output, the GenServer needs to handle port messages. Add:

```elixir
@impl true
def handle_info({port, {:data, data}}, state) do
  # Find which container this port belongs to
  case find_container_by_port(port, state) do
    {container_id, subscriber} when subscriber != nil ->
      # Parse NDJSON and send to subscriber
      lines = String.split(data, "\n", trim: true)
      for line <- lines do
        case Jason.decode(line) do
          {:ok, msg} ->
            send(subscriber, {:sandbox_output, container_id, msg})
          {:error, _} ->
            :ok
        end
      end
      {:noreply, state}

    _ ->
      {:noreply, state}
  end
end

defp find_container_by_port(port, state) do
  # This requires tracking port -> container_id mapping
  # For now, simplified - would need to extend state tracking
  {nil, nil}
end
```

**Note:** This task has some complexity around port tracking. The minimal approach is to have the channel poll or have the sandbox supervisor broadcast via Phoenix.PubSub. Let's use PubSub for cleaner separation.

**Step 3: Use Phoenix.PubSub instead**

Simpler approach - SandboxSupervisor broadcasts output to a PubSub topic:

In `sandbox_supervisor.ex`, add after spawning:

```elixir
# Broadcast that agent was spawned
Phoenix.PubSub.broadcast(
  OrchestratorWeb.PubSub,
  "sandbox:#{container.project_id}",
  {:agent_spawned, container}
)
```

In `project_channel.ex`, subscribe on join:

```elixir
def join("project:" <> project_id, _payload, socket) do
  # Subscribe to sandbox events for this project
  Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_id}")

  socket =
    socket
    |> assign(:project_id, project_id)
    |> assign(:lead_container_id, nil)

  send(self(), :send_initial_state)
  {:ok, socket}
end

@impl true
def handle_info({:sandbox_output, container_id, output}, socket) do
  push(socket, "agent_output", %{agent_id: container_id, output: output})
  {:noreply, socket}
end

@impl true
def handle_info({:agent_spawned, container}, socket) do
  push(socket, "agent_spawned", %{
    agent_id: container.id,
    type: to_string(container.type)
  })
  {:noreply, socket}
end
```

**Step 4: Add PubSub to orchestrator_web application**

Check `apps/orchestrator_web/lib/orchestrator_web/application.ex` for PubSub - Phoenix apps usually have it. If not, add to children:

```elixir
{Phoenix.PubSub, name: OrchestratorWeb.PubSub}
```

**Step 5: Run full test suite**

Run: `mix test`
Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex
git add apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex
git add apps/orchestrator_web/lib/orchestrator_web/application.ex
git commit -m "feat: add PubSub for sandbox output streaming to channels"
```

---

## Task 6: Integration Test - Manual Verification

**Files:** None (manual testing)

**Context:** Verify the full flow works end-to-end.

**Step 1: Start Phoenix server**

```bash
cd /home/stag/src/projects/i-love-you-3000
iex -S mix phx.server
```

**Step 2: Start TUI in another terminal**

```bash
cd /home/stag/src/projects/i-love-you-3000/apps/orchestrator_tui
mix run --no-halt -e "OrchestratorTui.App.run()"
```

Or if there's a mix task:
```bash
mix orchestrator.tui
```

**Step 3: Select a project**

- Navigate to a project or type a path
- Press Enter

**Step 4: Verify connection**

- Should see `[connected]` in status bar (not stuck on `[connecting...]`)

**Step 5: Send a chat message**

- Type a message and press Enter
- Should see Docker container start (check `docker ps`)
- Should receive response in chat

**Step 6: Verify Docker sandbox**

```bash
docker ps
```

Should show a container running `claude` or similar.

**Step 7: Document any issues**

If issues found, create follow-up tasks.

---

## Summary

| Task | Component | What it does |
|------|-----------|--------------|
| 1 | TUI | WebSocket client GenServer |
| 2 | TUI | Wire Connection to real WebSocket |
| 3 | Web | Wire ProjectChannel to SandboxSupervisor |
| 4 | Config | Use PortRunner in dev |
| 5 | Both | PubSub for output streaming |
| 6 | - | Integration test |

After completing all tasks:
- TUI connects via WebSocket to Phoenix
- Chat messages spawn real Docker sandboxes via PortRunner
- Output streams back through PubSub to channel to TUI
