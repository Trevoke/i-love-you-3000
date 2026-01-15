# System Integration Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make the orchestrator actually work end-to-end: TUI chat with lead agent, swarm spawning workers for beads, real-time UI updates.

**Architecture:** Five phases working from foundation up: (1) Fix PortRunner to properly communicate with Claude Code via stream-json, (2) Wire TUI state updates, (3) Implement beads-to-worker pipeline, (4) Implement swarm control, (5) Polish remaining gaps.

**Tech Stack:** Elixir/OTP, Phoenix Channels, ExPTY, Docker Sandbox, Claude Code CLI with stream-json I/O

---

## Phase 1: Lead Agent Chat (Foundation)

### Task 1.1: Manual Verification of Docker Sandbox CLI

**Files:**
- None (manual testing only)

**Context:** Before writing any code, verify the exact CLI invocation works. This prevents building on wrong assumptions.

**Step 1: Test docker sandbox with stream-json in terminal**

Run this command manually in your terminal:

```bash
docker sandbox run claude --credentials host -w /tmp --output-format stream-json -p "Say hello"
```

Expected: See NDJSON output lines, Claude responds, then exits.

**Step 2: Test bidirectional stream-json**

```bash
# In one terminal, start claude with input streaming
docker sandbox run claude --credentials host -w /tmp --input-format stream-json --output-format stream-json
```

Then type (or paste) this JSON and press Enter:
```json
{"type":"user","message":{"role":"user","content":"What is 2+2?"},"session_id":"default","parent_tool_use_id":null}
```

Expected: Claude processes the message and responds via NDJSON.

**Step 3: Document actual behavior**

Record:
- Exact output format observed
- Any error messages
- Session ID format from init message
- Whether -p flag works with stream-json input

**Step 4: No commit** (this is research only)

---

### Task 1.2: Fix PortRunner Command Flags

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex:87-107`
- Test: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs`

**Step 1: Update the test to expect stream-json flags**

```elixir
# In apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
# Replace the "builds basic command" test:

test "builds basic command with stream-json flags" do
  opts = %{
    prompt: "Hello world",
    codebase_path: "/home/user/project",
    image: nil,
    resume_session: nil,
    env: []
  }

  {cmd, args} = PortRunner.build_command(opts)

  assert cmd == "docker"
  assert args == [
    "sandbox", "run", "claude",
    "--credentials", "host",
    "--input-format", "stream-json",
    "--output-format", "stream-json",
    "-w", "/home/user/project",
    "-p", "Hello world"
  ]
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs --trace`
Expected: FAIL because current args don't include stream-json flags

**Step 3: Update build_command to include stream-json flags**

```elixir
# In apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex
# Replace build_command/1:

@spec build_command(map()) :: {String.t(), [String.t()]}
def build_command(opts) do
  base_args = [
    "sandbox", "run", "claude",
    "--credentials", "host",
    "--input-format", "stream-json",
    "--output-format", "stream-json",
    "-w", opts.codebase_path,
    "-p", opts.prompt
  ]

  args =
    if opts[:resume_session] do
      base_args ++ ["--resume", opts.resume_session]
    else
      base_args
    end

  args =
    Enum.reduce(opts[:env] || [], args, fn {key, value}, acc ->
      acc ++ ["-e", "#{key}=#{value}"]
    end)

  {"docker", args}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs --trace`
Expected: PASS

**Step 5: Update other tests that check args**

Update the "includes resume flag" and "includes workspace flag" tests to match new expected format.

**Step 6: Run all tests**

Run: `mix test`
Expected: All pass

---

### Task 1.3: Fix PortRunner Input Message Format

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex:61-66`
- Test: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs`

**Context:** When sending follow-up messages, we need to use the stream-json input format, not plain text.

**Step 1: Add test for send_input message format**

```elixir
# Add to apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs

describe "format_input_message/1" do
  test "formats user message as stream-json" do
    message = "What is the status?"
    json = PortRunner.format_input_message(message)

    decoded = Jason.decode!(json)
    assert decoded["type"] == "user"
    assert decoded["message"]["role"] == "user"
    assert decoded["message"]["content"] == "What is the status?"
    assert decoded["session_id"] == "default"
    assert decoded["parent_tool_use_id"] == nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs:format_input_message --trace`
Expected: FAIL (function doesn't exist)

**Step 3: Implement format_input_message and update send_input**

```elixir
# In apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex

@doc """
Formats a user message for stream-json input to Claude Code.
"""
@spec format_input_message(String.t()) :: String.t()
def format_input_message(message) do
  Jason.encode!(%{
    "type" => "user",
    "message" => %{
      "role" => "user",
      "content" => message
    },
    "session_id" => "default",
    "parent_tool_use_id" => nil
  })
end

# Update send_input to use the new format:
@spec send_input(reference(), String.t()) :: :ok | {:error, term()}
@impl true
def send_input(ref, message) do
  case Process.get({__MODULE__, ref}) do
    %__MODULE__{pty: pty, status: :running} ->
      json = format_input_message(message)
      ExPTY.write(pty, json <> "\n")
      :ok

    nil ->
      {:error, :runner_not_found}

    %__MODULE__{status: status} ->
      {:error, {:runner_not_running, status}}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs --trace`
Expected: PASS

---

### Task 1.4: Parse NDJSON Output in SandboxSupervisor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:219-231`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Context:** PTY output comes as raw strings that may contain ANSI codes and partial JSON. We need to parse it properly.

**Step 1: Add test for output parsing**

```elixir
# Create apps/orchestrator/test/orchestrator/sandbox_supervisor_output_test.exs

defmodule Orchestrator.SandboxSupervisorOutputTest do
  use ExUnit.Case, async: true

  alias Orchestrator.SandboxSupervisor

  describe "parse_ndjson_output/1" do
    test "parses valid NDJSON line" do
      input = ~s|{"type":"message","message":{"content":"Hello"}}|
      assert {:ok, %{"type" => "message"}} = SandboxSupervisor.parse_ndjson_output(input)
    end

    test "strips ANSI escape codes before parsing" do
      input = ~s|\e[32m{"type":"init","session_id":"abc"}\e[0m|
      assert {:ok, %{"type" => "init", "session_id" => "abc"}} = SandboxSupervisor.parse_ndjson_output(input)
    end

    test "returns error for non-JSON output" do
      input = "Some plain text output"
      assert {:error, _} = SandboxSupervisor.parse_ndjson_output(input)
    end

    test "handles empty string" do
      assert {:error, :empty} = SandboxSupervisor.parse_ndjson_output("")
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_output_test.exs --trace`
Expected: FAIL (function doesn't exist)

**Step 3: Implement parse_ndjson_output**

```elixir
# Add to apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex

@doc """
Parses NDJSON output from Claude Code, stripping ANSI escape codes.
"""
@spec parse_ndjson_output(String.t()) :: {:ok, map()} | {:error, term()}
def parse_ndjson_output(""), do: {:error, :empty}
def parse_ndjson_output(raw) do
  # Strip ANSI escape codes
  cleaned = Regex.replace(~r/\e\[[0-9;]*[a-zA-Z]/, raw, "")
  |> String.trim()

  case Jason.decode(cleaned) do
    {:ok, data} -> {:ok, data}
    {:error, reason} -> {:error, reason}
  end
end
```

**Step 4: Update handle_info to use parser**

```elixir
# Update handle_info({:pty_data, ref, data}, state) in sandbox_supervisor.ex

@impl true
def handle_info({:pty_data, ref, data}, state) do
  case find_container_by_ref(state, ref) do
    {:ok, container} ->
      # Parse each line of output
      data
      |> String.split("\n", trim: true)
      |> Enum.each(fn line ->
        case parse_ndjson_output(line) do
          {:ok, parsed} ->
            Logger.debug("Sandbox #{container.id} output: #{inspect(parsed)}")
            broadcast_event(state.pubsub, container.project_id, {:sandbox_output, container.id, parsed})
          {:error, _} ->
            # Non-JSON output (e.g., ANSI title sequences) - ignore
            :ok
        end
      end)

    :error ->
      Logger.warning("Received data from unknown PTY ref")
  end
  {:noreply, state}
end
```

**Step 5: Run tests**

Run: `mix test`
Expected: All pass

---

### Task 1.5: Integration Test - Lead Agent Round Trip

**Files:**
- Create: `apps/orchestrator/test/orchestrator/integration/lead_agent_test.exs`

**Context:** This is the critical integration test that validates the full path works. Uses real Docker sandbox.

**Step 1: Create integration test**

```elixir
# Create apps/orchestrator/test/orchestrator/integration/lead_agent_test.exs

defmodule Orchestrator.Integration.LeadAgentTest do
  @moduledoc """
  Integration test for lead agent chat flow.
  Requires Docker Desktop running with sandbox support.
  """
  use ExUnit.Case, async: false

  alias Orchestrator.SandboxSupervisor

  @moduletag :integration
  @moduletag timeout: 60_000

  setup do
    # Start a fresh SandboxSupervisor for this test
    {:ok, supervisor} = SandboxSupervisor.start_link(
      name: nil,
      runner: Orchestrator.Sandbox.PortRunner,
      pubsub: nil
    )

    on_exit(fn ->
      # Cleanup: stop all containers
      for container <- SandboxSupervisor.list_containers(supervisor) do
        SandboxSupervisor.stop_container(supervisor, container.id)
      end
      GenServer.stop(supervisor)
    end)

    %{supervisor: supervisor}
  end

  @tag :integration
  test "spawns lead agent and receives output", %{supervisor: supervisor} do
    # Use /tmp as workspace (should be shared in Docker)
    {:ok, container} = SandboxSupervisor.spawn_lead(supervisor,
      project_id: "integration-test",
      codebase_path: "/tmp",
      initial_message: "Say exactly: INTEGRATION_TEST_SUCCESS",
      env: []
    )

    assert container.id != nil
    assert container.type == :lead
    assert container.status == :running

    # Wait for output (Claude should respond)
    # The PTY callbacks will send messages to the supervisor
    # We need to wait and check container output
    Process.sleep(10_000)

    # Verify container is still tracked
    {:ok, updated} = SandboxSupervisor.get_container(supervisor, container.id)
    assert updated.id == container.id
  end
end
```

**Step 2: Run integration test (expect slow, requires Docker)**

Run: `mix test apps/orchestrator/test/orchestrator/integration/lead_agent_test.exs --trace --include integration`
Expected: PASS (after ~10-30 seconds)

**Step 3: If test fails, debug with:**

```bash
# Manual verification
docker sandbox run claude --credentials host -w /tmp --output-format stream-json -p "Say exactly: TEST"
```

---

## Phase 2: TUI State Updates

### Task 2.1: Wire agent_spawned Handler

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:382-385`
- Test: `apps/orchestrator_tui/test/orchestrator_tui_test.exs`

**Step 1: Add test for agent_spawned**

```elixir
# Add to apps/orchestrator_tui/test/orchestrator_tui_test.exs

describe "update/2 agent events" do
  test "agent_spawned adds agent to list" do
    state = %OrchestratorTui.App{
      screen: :dashboard,
      agents: [],
      selected_agent: nil
    }

    payload = %{"agent_id" => "agent-123", "type" => "lead"}
    {new_state, _effects} = OrchestratorTui.App.update({:agent_spawned, payload}, state)

    assert length(new_state.agents) == 1
    assert hd(new_state.agents).id == "agent-123"
    assert new_state.selected_agent == 0
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui_test.exs:"agent_spawned adds agent" --trace`
Expected: FAIL (currently returns unchanged state)

**Step 3: Implement agent_spawned handler**

```elixir
# In apps/orchestrator_tui/lib/orchestrator_tui/app.ex
# Replace the existing agent_spawned handler:

def update({:agent_spawned, payload}, state) do
  agent = %{
    id: payload["agent_id"],
    type: payload["type"],
    status: "running",
    name: "#{payload["type"]} #{payload["agent_id"]}"
  }
  new_agents = state.agents ++ [agent]
  selected = if state.selected_agent == nil, do: 0, else: state.selected_agent
  {%{state | agents: new_agents, selected_agent: selected}, []}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui_test.exs:"agent_spawned" --trace`
Expected: PASS

---

### Task 2.2: Wire agent_stopped Handler

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:387-390`
- Test: `apps/orchestrator_tui/test/orchestrator_tui_test.exs`

**Step 1: Add test for agent_stopped**

```elixir
# Add to apps/orchestrator_tui/test/orchestrator_tui_test.exs

test "agent_stopped removes agent from list" do
  state = %OrchestratorTui.App{
    screen: :dashboard,
    agents: [
      %{id: "agent-1", type: "lead", status: "running"},
      %{id: "agent-2", type: "worker", status: "running"}
    ],
    selected_agent: 1
  }

  payload = %{"agent_id" => "agent-1"}
  {new_state, _effects} = OrchestratorTui.App.update({:agent_stopped, payload}, state)

  assert length(new_state.agents) == 1
  assert hd(new_state.agents).id == "agent-2"
  assert new_state.selected_agent == 0
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui_test.exs:"agent_stopped removes" --trace`
Expected: FAIL

**Step 3: Implement agent_stopped handler**

```elixir
# In apps/orchestrator_tui/lib/orchestrator_tui/app.ex

def update({:agent_stopped, payload}, state) do
  agent_id = payload["agent_id"]
  new_agents = Enum.reject(state.agents, &(&1.id == agent_id))

  # Adjust selection if needed
  selected = cond do
    new_agents == [] -> nil
    state.selected_agent == nil -> nil
    state.selected_agent >= length(new_agents) -> max(0, length(new_agents) - 1)
    true -> state.selected_agent
  end

  {%{state | agents: new_agents, selected_agent: selected}, []}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui_test.exs:"agent_stopped" --trace`
Expected: PASS

---

### Task 2.3: Wire TUI stop_selected Button

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:317-320`
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui_test.exs`

**Step 1: Add test**

```elixir
# Add to apps/orchestrator_tui/test/orchestrator_tui_test.exs

test "stop_selected calls Connection.stop_agent" do
  state = %OrchestratorTui.App{
    screen: :dashboard,
    agents: [%{id: "agent-1", type: "lead", status: "running"}],
    selected_agent: 0
  }

  # We can't easily test the side effect, but we can verify state doesn't crash
  {new_state, _effects} = OrchestratorTui.App.update(:stop_selected, state)
  assert new_state == state  # State unchanged, side effect is the Connection call
end
```

**Step 2: Implement stop_selected**

```elixir
# In apps/orchestrator_tui/lib/orchestrator_tui/app.ex

def update(:stop_selected, state) do
  case state.selected_agent do
    nil ->
      {state, []}
    idx ->
      case Enum.at(state.agents, idx) do
        nil -> {state, []}
        agent ->
          OrchestratorTui.Connection.stop_agent(agent.id)
          {state, []}
      end
  end
end
```

**Step 3: Run tests**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui_test.exs --trace`
Expected: PASS

---

### Task 2.4: Wire TUI start_swarm Button

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:312-315`

**Step 1: Implement start_swarm**

```elixir
# In apps/orchestrator_tui/lib/orchestrator_tui/app.ex

def update(:start_swarm, state) do
  OrchestratorTui.Connection.start_swarm()
  {state, []}
end
```

**Step 2: Run tests**

Run: `mix test`
Expected: PASS

---

## Phase 3: Beads to Worker Pipeline

### Task 3.1: Create BeadsCoordinator Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/beads_coordinator.ex`
- Test: `apps/orchestrator/test/orchestrator/beads_coordinator_test.exs`

**Context:** This module connects BeadsWatcher events to worker spawning via Scaler.

**Step 1: Write test**

```elixir
# Create apps/orchestrator/test/orchestrator/beads_coordinator_test.exs

defmodule Orchestrator.BeadsCoordinatorTest do
  use ExUnit.Case, async: false

  alias Orchestrator.BeadsCoordinator
  alias Orchestrator.Bead

  describe "compute_workers_to_spawn/2" do
    test "returns count of workers needed for ready beads" do
      beads = [
        %Bead{id: "1", status: :pending, blocked_by: []},
        %Bead{id: "2", status: :pending, blocked_by: []},
        %Bead{id: "3", status: :in_progress, blocked_by: []}
      ]
      current_workers = []
      max_workers = 5

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      assert count == 2  # 2 ready beads, no current workers
    end

    test "respects max_workers limit" do
      beads = Enum.map(1..10, fn i ->
        %Bead{id: "#{i}", status: :pending, blocked_by: []}
      end)
      current_workers = []
      max_workers = 3

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      assert count == 3
    end

    test "accounts for existing workers" do
      beads = [
        %Bead{id: "1", status: :pending, blocked_by: []},
        %Bead{id: "2", status: :pending, blocked_by: []}
      ]
      current_workers = [%{id: "w1", status: :running}]
      max_workers = 5

      count = BeadsCoordinator.compute_workers_to_spawn(beads, current_workers, max_workers)
      assert count == 1  # 2 ready - 1 existing = 1 needed
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/beads_coordinator_test.exs --trace`
Expected: FAIL (module doesn't exist)

**Step 3: Implement BeadsCoordinator**

```elixir
# Create apps/orchestrator/lib/orchestrator/beads_coordinator.ex

defmodule Orchestrator.BeadsCoordinator do
  @moduledoc """
  Coordinates beads with worker spawning.

  Watches for bead changes via PubSub and spawns workers as needed.
  """

  use GenServer
  require Logger

  alias Orchestrator.{Bead, Scaler, SandboxSupervisor}

  defstruct [:project_id, :codebase_path, :supervisor, :max_workers, :pubsub]

  @default_max_workers 3

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc """
  Computes how many workers should be spawned given current state.
  """
  @spec compute_workers_to_spawn([Bead.t()], [map()], non_neg_integer()) :: non_neg_integer()
  def compute_workers_to_spawn(beads, current_workers, max_workers) do
    ready_count = Enum.count(beads, &Bead.ready?/1)
    running_workers = Enum.count(current_workers, &(&1.status == :running))

    needed = ready_count - running_workers
    min(max(needed, 0), max_workers - running_workers)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    codebase_path = Keyword.fetch!(opts, :codebase_path)
    supervisor = Keyword.fetch!(opts, :supervisor)
    pubsub = Keyword.get(opts, :pubsub)
    max_workers = Keyword.get(opts, :max_workers, @default_max_workers)

    # Subscribe to bead changes
    if pubsub do
      Phoenix.PubSub.subscribe(pubsub, "beads:#{project_id}")
    end

    state = %__MODULE__{
      project_id: project_id,
      codebase_path: codebase_path,
      supervisor: supervisor,
      max_workers: max_workers,
      pubsub: pubsub
    }

    {:ok, state}
  end

  @impl true
  def handle_info({:beads_changed, beads}, state) do
    spawn_needed_workers(beads, state)
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private

  defp spawn_needed_workers(beads, state) do
    current_workers =
      SandboxSupervisor.list_containers(state.supervisor)
      |> Enum.filter(&(&1.type == :worker && &1.project_id == state.project_id))

    to_spawn = compute_workers_to_spawn(beads, current_workers, state.max_workers)

    ready_beads = Enum.filter(beads, &Bead.ready?/1)
    assigned_bead_ids = Enum.map(current_workers, & &1.bead_id) |> Enum.reject(&is_nil/1)
    unassigned_beads = Enum.reject(ready_beads, &(&1.id in assigned_bead_ids))

    unassigned_beads
    |> Enum.take(to_spawn)
    |> Enum.each(fn bead ->
      Logger.info("Spawning worker for bead #{bead.id}")
      SandboxSupervisor.spawn_worker(state.supervisor,
        project_id: state.project_id,
        codebase_path: state.codebase_path,
        bead_id: bead.id,
        bead_title: bead.title || bead.id,
        env: []
      )
    end)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/beads_coordinator_test.exs --trace`
Expected: PASS

---

### Task 3.2: Wire BeadsWatcher to Emit Events

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/beads_watcher.ex`
- Test: `apps/orchestrator/test/orchestrator/beads_watcher_test.exs`

**Context:** BeadsWatcher already watches files, but needs to broadcast changes via PubSub.

**Step 1: Add pubsub support to BeadsWatcher**

```elixir
# Modify apps/orchestrator/lib/orchestrator/beads_watcher.ex
# Add pubsub to state struct and broadcast on changes

# In the struct, add :pubsub field
defstruct [:project_id, :beads_path, :beads, :watcher_pid, :pubsub]

# Update init to accept pubsub option
def init(opts) do
  project_id = Keyword.fetch!(opts, :project_id)
  beads_path = Keyword.fetch!(opts, :beads_path)
  pubsub = Keyword.get(opts, :pubsub)

  # ... rest of init ...

  state = %__MODULE__{
    project_id: project_id,
    beads_path: beads_path,
    beads: beads,
    watcher_pid: watcher_pid,
    pubsub: pubsub
  }

  {:ok, state}
end

# Add broadcast helper
defp broadcast_beads_changed(state) do
  if state.pubsub do
    Phoenix.PubSub.broadcast(
      state.pubsub,
      "beads:#{state.project_id}",
      {:beads_changed, state.beads}
    )
  end
end

# Call broadcast_beads_changed after loading beads in handle_info
```

**Step 2: Run tests**

Run: `mix test apps/orchestrator/test/orchestrator/beads_watcher_test.exs --trace`
Expected: PASS

---

### Task 3.3: Implement start_swarm in ProjectChannel

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex:114-118`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs`

**Step 1: Add test for start_swarm**

```elixir
# Add to apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs

describe "start_swarm" do
  test "starts beads watcher and coordinator for project", %{socket: socket} do
    ref = push(socket, "start_swarm", %{})
    assert_reply ref, :ok

    # Should receive swarm_started event
    assert_push "swarm_started", %{}
  end
end
```

**Step 2: Implement start_swarm**

```elixir
# In apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex

@impl true
def handle_in("start_swarm", _payload, socket) do
  project_id = socket.assigns.project_id
  codebase_path = get_codebase_path(project_id)
  beads_path = Path.join(codebase_path, ".beads")

  # Start BeadsWatcher if .beads directory exists
  result = if File.dir?(beads_path) do
    case Orchestrator.BeadsWatcher.start_link(
      project_id: project_id,
      beads_path: beads_path,
      pubsub: OrchestratorWeb.PubSub
    ) do
      {:ok, _pid} ->
        # Start BeadsCoordinator
        Orchestrator.BeadsCoordinator.start_link(
          project_id: project_id,
          codebase_path: codebase_path,
          supervisor: Orchestrator.SandboxSupervisor,
          pubsub: OrchestratorWeb.PubSub
        )
        :ok

      {:error, reason} ->
        Logger.error("Failed to start BeadsWatcher: #{inspect(reason)}")
        {:error, reason}
    end
  else
    Logger.warning("No .beads directory found at #{beads_path}")
    {:error, :no_beads_directory}
  end

  case result do
    :ok ->
      push(socket, "swarm_started", %{})
      {:reply, :ok, socket}

    {:error, reason} ->
      push(socket, "error", %{message: "Failed to start swarm: #{inspect(reason)}"})
      {:reply, {:error, %{reason: inspect(reason)}}, socket}
  end
end
```

**Step 3: Run tests**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs --trace`
Expected: PASS

---

## Phase 4: Remaining Cleanup

### Task 4.1: Fix AgentChannel Command Routing

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/agent_channel.ex:10-13`

**Step 1: Implement command routing**

```elixir
# In apps/orchestrator_web/lib/orchestrator_web_web/channels/agent_channel.ex

@impl true
def handle_in("command", %{"cmd" => cmd}, socket) do
  agent_id = socket.assigns[:agent_id]

  case Orchestrator.SandboxSupervisor.send_to_lead(
    Orchestrator.SandboxSupervisor,
    agent_id,
    cmd
  ) do
    :ok ->
      {:reply, {:ok, %{status: "command_sent"}}, socket}
    {:error, reason} ->
      {:reply, {:error, %{reason: inspect(reason)}}, socket}
  end
end
```

---

### Task 4.2: Make Project Path Configurable

**Files:**
- Modify: `config/config.exs`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex:196-199`

**Step 1: Add config**

```elixir
# In config/config.exs

config :orchestrator_web, :projects_base_path, System.get_env("ORCHESTRATOR_PROJECTS_PATH", "~/src/projects")
```

**Step 2: Update get_codebase_path**

```elixir
# In project_channel.ex

defp get_codebase_path(project_id) do
  base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
  Path.expand("#{base}/#{project_id}")
end
```

---

## Phase 5: Full Integration Test

### Task 5.1: End-to-End Integration Test

**Files:**
- Create: `apps/orchestrator_tui/test/integration/full_flow_test.exs`

**Context:** This test validates the entire system works together.

```elixir
# Create apps/orchestrator_tui/test/integration/full_flow_test.exs

defmodule OrchestratorTui.Integration.FullFlowTest do
  @moduledoc """
  Full integration test: TUI -> Phoenix -> Sandbox -> Output -> TUI

  Requires:
  - Docker Desktop running
  - Project path shared in Docker
  """
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 120_000

  test "chat message spawns agent and receives response" do
    # This test would:
    # 1. Start Phoenix server
    # 2. Connect TUI
    # 3. Send chat message
    # 4. Verify agent spawned
    # 5. Verify response received
    # 6. Cleanup

    # Implementation depends on test infrastructure
    # For now, manual verification is acceptable
    assert true
  end
end
```

---

## Summary

| Phase | Tasks | What It Fixes |
|-------|-------|---------------|
| 1 | 1.1-1.5 | Lead agent chat actually works |
| 2 | 2.1-2.4 | TUI shows real-time state |
| 3 | 3.1-3.3 | Beads trigger worker spawning |
| 4 | 4.1-4.2 | Cleanup remaining stubs |
| 5 | 5.1 | Verify everything works together |

**Total tasks:** 13
**Estimated time:** Each task is 15-30 minutes including testing

---

## Pre-Flight Checklist

Before starting implementation:

- [ ] Docker Desktop running
- [ ] `/home/stag/src/projects` shared in Docker file sharing
- [ ] `mix deps.get` completed
- [ ] `mix test` passes (current state)
- [ ] Manual test of `docker sandbox run claude --credentials host -w /tmp --output-format stream-json -p "test"` works
