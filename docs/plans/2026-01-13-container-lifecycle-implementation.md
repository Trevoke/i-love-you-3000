# Container Lifecycle Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Implement the container lifecycle system that spawns, communicates with, and tears down Docker-sandboxed Claude Code instances.

**Architecture:** The orchestrator uses `docker sandbox run claude` with JSON streaming for I/O. Workers are fire-and-watch (initial prompt, wait for result). Lead agents use multi-turn stdin streaming. An NDJSON parser processes container output. ContainerMgr orchestrates spawning based on ready beads.

**Tech Stack:** Elixir, Port for process I/O, Jason for JSON, Phoenix Channels for TUI communication.

**Reference:** `docs/plans/2026-01-13-container-lifecycle-design.md`

---

## Phase 1: NDJSON Stream Parser

### Task 1.1: Create NDJSON Parser Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/ndjson_parser.ex`
- Test: `apps/orchestrator/test/orchestrator/ndjson_parser_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/ndjson_parser_test.exs`:
```elixir
defmodule Orchestrator.NdjsonParserTest do
  use ExUnit.Case, async: true

  alias Orchestrator.NdjsonParser

  describe "parse_line/1" do
    test "parses valid JSON line" do
      line = ~s({"type": "assistant", "message": "hello"})
      assert {:ok, %{"type" => "assistant", "message" => "hello"}} = NdjsonParser.parse_line(line)
    end

    test "returns error for invalid JSON" do
      assert {:error, _} = NdjsonParser.parse_line("not json")
    end

    test "handles empty line" do
      assert {:ok, :empty} = NdjsonParser.parse_line("")
      assert {:ok, :empty} = NdjsonParser.parse_line("   ")
    end
  end

  describe "message_type/1" do
    test "extracts type from parsed message" do
      assert :system = NdjsonParser.message_type(%{"type" => "system"})
      assert :assistant = NdjsonParser.message_type(%{"type" => "assistant"})
      assert :user = NdjsonParser.message_type(%{"type" => "user"})
      assert :result = NdjsonParser.message_type(%{"type" => "result"})
      assert :unknown = NdjsonParser.message_type(%{"foo" => "bar"})
    end
  end

  describe "is_completion?/1" do
    test "returns true for result messages" do
      assert NdjsonParser.is_completion?(%{"type" => "result", "subtype" => "success"})
      assert NdjsonParser.is_completion?(%{"type" => "result", "subtype" => "error"})
    end

    test "returns false for non-result messages" do
      refute NdjsonParser.is_completion?(%{"type" => "assistant"})
      refute NdjsonParser.is_completion?(%{"type" => "system"})
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/ndjson_parser_test.exs
```

Expected: FAIL - module Orchestrator.NdjsonParser not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/ndjson_parser.ex`:
```elixir
defmodule Orchestrator.NdjsonParser do
  @moduledoc """
  Parses newline-delimited JSON (NDJSON) output from Claude Code containers.
  """

  @type message_type :: :system | :assistant | :user | :result | :stream_event | :unknown

  @doc """
  Parses a single line of NDJSON.
  """
  @spec parse_line(String.t()) :: {:ok, map() | :empty} | {:error, term()}
  def parse_line(line) do
    trimmed = String.trim(line)

    if trimmed == "" do
      {:ok, :empty}
    else
      Jason.decode(trimmed)
    end
  end

  @doc """
  Extracts the message type from a parsed message.
  """
  @spec message_type(map()) :: message_type()
  def message_type(%{"type" => "system"}), do: :system
  def message_type(%{"type" => "assistant"}), do: :assistant
  def message_type(%{"type" => "user"}), do: :user
  def message_type(%{"type" => "result"}), do: :result
  def message_type(%{"type" => "stream_event"}), do: :stream_event
  def message_type(_), do: :unknown

  @doc """
  Returns true if this message signals completion.
  """
  @spec is_completion?(map()) :: boolean()
  def is_completion?(%{"type" => "result"}), do: true
  def is_completion?(_), do: false
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/ndjson_parser_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add NDJSON parser for container output"
```

---

## Phase 2: Sandbox Runner

### Task 2.1: Create Sandbox Runner Behaviour

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/sandbox/runner.ex`
- Test: (behaviour only, no test needed)

**Step 1: Create the behaviour**

Create `apps/orchestrator/lib/orchestrator/sandbox/runner.ex`:
```elixir
defmodule Orchestrator.Sandbox.Runner do
  @moduledoc """
  Behaviour for running Claude Code in Docker sandbox.
  """

  @type run_opts :: %{
          prompt: String.t(),
          codebase_path: String.t(),
          image: String.t() | nil,
          resume_session: String.t() | nil,
          env: [{String.t(), String.t()}]
        }

  @type stream_message :: map()

  @doc """
  Starts a sandbox container with the given options.
  Returns a reference that can be used for streaming.
  """
  @callback start(run_opts()) :: {:ok, reference()} | {:error, term()}

  @doc """
  Sends input to a running sandbox (for multi-turn conversations).
  """
  @callback send_input(reference(), String.t()) :: :ok | {:error, term()}

  @doc """
  Stops a running sandbox.
  """
  @callback stop(reference()) :: :ok | {:error, term()}
end
```

**Step 2: Commit**

```bash
git add -A
git commit -m "feat: add Sandbox.Runner behaviour"
```

---

### Task 2.2: Create Mock Sandbox Runner

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/sandbox/mock_runner.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/mock_runner_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/sandbox/mock_runner_test.exs`:
```elixir
defmodule Orchestrator.Sandbox.MockRunnerTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Sandbox.MockRunner

  describe "start/1" do
    test "returns ok with reference" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/tmp/test",
        image: nil,
        resume_session: nil,
        env: []
      }

      assert {:ok, ref} = MockRunner.start(opts)
      assert is_reference(ref)
    end
  end

  describe "send_input/2" do
    test "accepts input for running sandbox" do
      {:ok, ref} = MockRunner.start(%{prompt: "Hi", codebase_path: "/tmp", image: nil, resume_session: nil, env: []})
      assert :ok = MockRunner.send_input(ref, "follow up message")
    end
  end

  describe "stop/1" do
    test "stops running sandbox" do
      {:ok, ref} = MockRunner.start(%{prompt: "Hi", codebase_path: "/tmp", image: nil, resume_session: nil, env: []})
      assert :ok = MockRunner.stop(ref)
    end
  end

  describe "get_messages/1" do
    test "returns simulated messages" do
      {:ok, ref} = MockRunner.start(%{prompt: "Hi", codebase_path: "/tmp", image: nil, resume_session: nil, env: []})
      messages = MockRunner.get_messages(ref)
      assert is_list(messages)
      assert Enum.any?(messages, &(&1["type"] == "result"))
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox/mock_runner_test.exs
```

Expected: FAIL - module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/sandbox/mock_runner.ex`:
```elixir
defmodule Orchestrator.Sandbox.MockRunner do
  @moduledoc """
  Mock sandbox runner for testing.
  Simulates Claude Code sandbox behavior without Docker.
  """

  @behaviour Orchestrator.Sandbox.Runner

  use Agent

  def start_link(_opts) do
    Agent.start_link(fn -> %{} end, name: __MODULE__)
  end

  @impl true
  def start(opts) do
    ref = make_ref()

    state = %{
      prompt: opts.prompt,
      codebase_path: opts.codebase_path,
      messages: generate_mock_messages(opts),
      status: :running
    }

    ensure_started()
    Agent.update(__MODULE__, &Map.put(&1, ref, state))
    {:ok, ref}
  end

  @impl true
  def send_input(ref, message) do
    ensure_started()
    Agent.update(__MODULE__, fn state ->
      update_in(state, [ref, :messages], fn msgs ->
        msgs ++ [%{"type" => "user", "message" => message}]
      end)
    end)
    :ok
  end

  @impl true
  def stop(ref) do
    ensure_started()
    Agent.update(__MODULE__, &Map.delete(&1, ref))
    :ok
  end

  @doc """
  Test helper: get simulated messages for a sandbox.
  """
  def get_messages(ref) do
    ensure_started()
    Agent.get(__MODULE__, fn state ->
      get_in(state, [ref, :messages]) || []
    end)
  end

  defp ensure_started do
    case Process.whereis(__MODULE__) do
      nil -> start_link([])
      _pid -> :ok
    end
  end

  defp generate_mock_messages(opts) do
    [
      %{"type" => "system", "subtype" => "init", "session_id" => generate_session_id()},
      %{"type" => "assistant", "message" => %{"content" => [%{"type" => "text", "text" => "Working on: #{opts.prompt}"}]}},
      %{"type" => "result", "subtype" => "success", "num_turns" => 1}
    ]
  end

  defp generate_session_id do
    "mock-session-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox/mock_runner_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add MockRunner for sandbox testing"
```

---

### Task 2.3: Create Real Sandbox Runner (Port-based)

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs`:
```elixir
defmodule Orchestrator.Sandbox.PortRunnerTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Sandbox.PortRunner

  describe "build_command/1" do
    test "builds basic command" do
      opts = %{
        prompt: "Hello world",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: nil,
        env: []
      }

      {cmd, args} = PortRunner.build_command(opts)

      assert cmd == "docker"
      assert "sandbox" in args
      assert "run" in args
      assert "claude" in args
      assert "--output-format" in args
      assert "stream-json" in args
      assert "-p" in args
    end

    test "includes resume flag when session provided" do
      opts = %{
        prompt: "Continue",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: "session-123",
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "--resume" in args
      assert "session-123" in args
    end

    test "includes workspace flag" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/home/user/myproject",
        image: nil,
        resume_session: nil,
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "-w" in args
      assert "/home/user/myproject" in args
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
```

Expected: FAIL - module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex`:
```elixir
defmodule Orchestrator.Sandbox.PortRunner do
  @moduledoc """
  Runs Claude Code in Docker sandbox using Erlang ports for I/O streaming.

  Uses: docker sandbox run claude --input-format stream-json --output-format stream-json
  """

  @behaviour Orchestrator.Sandbox.Runner

  require Logger

  defstruct [:port, :ref, :owner, :session_id, :status]

  @impl true
  def start(opts) do
    ref = make_ref()
    owner = self()

    {cmd, args} = build_command(opts)

    port_opts = [
      :binary,
      :exit_status,
      :use_stdio,
      :stderr_to_stdout,
      args: args
    ]

    try do
      port = Port.open({:spawn_executable, System.find_executable(cmd)}, port_opts)

      state = %__MODULE__{
        port: port,
        ref: ref,
        owner: owner,
        session_id: nil,
        status: :running
      }

      # Store state in process dictionary for now
      # In production, this would be a GenServer
      Process.put({__MODULE__, ref}, state)

      {:ok, ref}
    rescue
      e -> {:error, e}
    end
  end

  @impl true
  def send_input(ref, message) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{port: port, status: :running} ->
        json = Jason.encode!(%{"type" => "user", "message" => message})
        Port.command(port, json <> "\n")
        :ok

      nil ->
        {:error, :not_found}

      %__MODULE__{status: status} ->
        {:error, {:not_running, status}}
    end
  end

  @impl true
  def stop(ref) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{port: port} = state ->
        Port.close(port)
        Process.put({__MODULE__, ref}, %{state | status: :stopped})
        :ok

      nil ->
        {:error, :not_found}
    end
  end

  @doc """
  Builds the docker sandbox command and arguments.
  """
  @spec build_command(map()) :: {String.t(), [String.t()]}
  def build_command(opts) do
    args = [
      "sandbox", "run", "claude",
      "--input-format", "stream-json",
      "--output-format", "stream-json",
      "-w", opts.codebase_path,
      "-p", opts.prompt
    ]

    args =
      if opts[:resume_session] do
        args ++ ["--resume", opts.resume_session]
      else
        args
      end

    args =
      Enum.reduce(opts[:env] || [], args, fn {key, value}, acc ->
        acc ++ ["-e", "#{key}=#{value}"]
      end)

    {"docker", args}
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add PortRunner for real Docker sandbox execution"
```

---

## Phase 3: Container Type Support

### Task 3.1: Add Container Type to Container Struct

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/container.ex`
- Modify: `apps/orchestrator/test/orchestrator/container_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/container_test.exs`:
```elixir
describe "container types" do
  test "creates lead container" do
    container = Container.new(
      project_id: "p1",
      codebase_path: "/code",
      type: :lead
    )
    assert container.type == :lead
  end

  test "creates worker container" do
    container = Container.new(
      project_id: "p1",
      codebase_path: "/code",
      type: :worker,
      bead_id: "bd-123"
    )
    assert container.type == :worker
    assert container.current_bead == "bd-123"
  end

  test "creates image_builder container" do
    container = Container.new(
      project_id: "p1",
      codebase_path: "/code",
      type: :image_builder,
      acceptance_criteria: "must run mix commands"
    )
    assert container.type == :image_builder
    assert container.acceptance_criteria == "must run mix commands"
  end

  test "defaults to worker type" do
    container = Container.new(project_id: "p1", codebase_path: "/code")
    assert container.type == :worker
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_test.exs
```

Expected: FAIL - container.type undefined

**Step 3: Update implementation**

Modify `apps/orchestrator/lib/orchestrator/container.ex`:
```elixir
defmodule Orchestrator.Container do
  @moduledoc """
  Represents a Docker container running a Claude Code instance.
  """

  @type status :: :pending | :running | :idle | :terminated
  @type container_type :: :lead | :worker | :image_builder

  @type t :: %__MODULE__{
          id: String.t(),
          docker_id: String.t() | nil,
          project_id: String.t(),
          codebase_path: String.t(),
          type: container_type(),
          status: status(),
          started_at: DateTime.t() | nil,
          current_bead: String.t() | nil,
          terminated_reason: atom() | nil,
          session_id: String.t() | nil,
          acceptance_criteria: String.t() | nil
        }

  defstruct [
    :id,
    :docker_id,
    :project_id,
    :codebase_path,
    :started_at,
    :current_bead,
    :terminated_reason,
    :session_id,
    :acceptance_criteria,
    type: :worker,
    status: :pending
  ]

  @doc """
  Creates a new container struct with a generated ID.
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      id: generate_id(),
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      type: Keyword.get(opts, :type, :worker),
      current_bead: Keyword.get(opts, :bead_id),
      acceptance_criteria: Keyword.get(opts, :acceptance_criteria),
      status: :pending
    }
  end

  defp generate_id do
    "agent-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
  end

  @doc """
  Transitions container to running state.
  """
  @spec start(t(), String.t()) :: {:ok, t()} | {:error, String.t()}
  def start(%__MODULE__{status: :pending} = container, docker_id) do
    {:ok, %{container | status: :running, docker_id: docker_id, started_at: DateTime.utc_now()}}
  end

  def start(%__MODULE__{status: status}, _docker_id) do
    {:error, "cannot start container in #{status} state"}
  end

  @doc """
  Transitions container to idle state.
  """
  @spec idle(t()) :: {:ok, t()} | {:error, String.t()}
  def idle(%__MODULE__{status: :running} = container) do
    {:ok, %{container | status: :idle, current_bead: nil}}
  end

  def idle(%__MODULE__{status: status}) do
    {:error, "cannot idle container in #{status} state"}
  end

  @doc """
  Transitions container to terminated state.
  """
  @spec terminate(t(), atom()) :: {:ok, t()}
  def terminate(%__MODULE__{} = container, reason) do
    {:ok, %{container | status: :terminated, terminated_reason: reason}}
  end

  @doc """
  Sets the session ID for lead containers.
  """
  @spec set_session_id(t(), String.t()) :: t()
  def set_session_id(%__MODULE__{} = container, session_id) do
    %{container | session_id: session_id}
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add container types (lead, worker, image_builder)"
```

---

## Phase 4: Sandbox Supervisor

### Task 4.1: Create SandboxSupervisor GenServer

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`:
```elixir
defmodule Orchestrator.SandboxSupervisorTest do
  use ExUnit.Case, async: false

  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Container
  alias Orchestrator.Sandbox.MockRunner

  setup do
    {:ok, pid} = SandboxSupervisor.start_link(
      name: :test_sandbox_sup,
      runner: MockRunner
    )
    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
    end)
    %{supervisor: pid}
  end

  describe "spawn_worker/3" do
    test "spawns a worker container for a bead", %{supervisor: sup} do
      assert {:ok, container} = SandboxSupervisor.spawn_worker(
        sup,
        project_id: "test-project",
        codebase_path: "/tmp/code",
        bead_id: "bd-123",
        bead_title: "Implement feature X"
      )

      assert container.type == :worker
      assert container.current_bead == "bd-123"
      assert container.status == :running
    end
  end

  describe "spawn_lead/2" do
    test "spawns a lead container for user chat", %{supervisor: sup} do
      assert {:ok, container} = SandboxSupervisor.spawn_lead(
        sup,
        project_id: "test-project",
        codebase_path: "/tmp/code",
        initial_message: "Hello, let's plan a feature"
      )

      assert container.type == :lead
      assert container.status == :running
    end
  end

  describe "send_to_lead/3" do
    test "sends message to running lead", %{supervisor: sup} do
      {:ok, container} = SandboxSupervisor.spawn_lead(
        sup,
        project_id: "test-project",
        codebase_path: "/tmp/code",
        initial_message: "Hello"
      )

      assert :ok = SandboxSupervisor.send_to_lead(sup, container.id, "Follow up message")
    end
  end

  describe "stop_container/2" do
    test "stops a running container", %{supervisor: sup} do
      {:ok, container} = SandboxSupervisor.spawn_lead(
        sup,
        project_id: "test-project",
        codebase_path: "/tmp/code",
        initial_message: "Hello"
      )

      assert :ok = SandboxSupervisor.stop_container(sup, container.id)
    end
  end

  describe "list_containers/1" do
    test "lists all containers", %{supervisor: sup} do
      {:ok, _} = SandboxSupervisor.spawn_lead(sup, project_id: "p1", codebase_path: "/tmp", initial_message: "Hi")
      {:ok, _} = SandboxSupervisor.spawn_worker(sup, project_id: "p1", codebase_path: "/tmp", bead_id: "bd-1", bead_title: "Task")

      containers = SandboxSupervisor.list_containers(sup)
      assert length(containers) == 2
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
```

Expected: FAIL - module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`:
```elixir
defmodule Orchestrator.SandboxSupervisor do
  @moduledoc """
  Manages sandbox container lifecycles.
  Spawns workers for beads, lead agents for user chat, and image-builders.
  """

  use GenServer
  require Logger

  alias Orchestrator.Container
  alias Orchestrator.NdjsonParser

  defstruct [:runner, containers: %{}, sandbox_refs: %{}]

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    runner = Keyword.fetch!(opts, :runner)
    GenServer.start_link(__MODULE__, %{runner: runner}, name: name)
  end

  @doc """
  Spawns a worker container for a bead.
  """
  def spawn_worker(server, opts) do
    GenServer.call(server, {:spawn_worker, opts})
  end

  @doc """
  Spawns a lead container for user conversation.
  """
  def spawn_lead(server, opts) do
    GenServer.call(server, {:spawn_lead, opts})
  end

  @doc """
  Spawns an image-builder container.
  """
  def spawn_image_builder(server, opts) do
    GenServer.call(server, {:spawn_image_builder, opts})
  end

  @doc """
  Sends a message to a running lead container.
  """
  def send_to_lead(server, container_id, message) do
    GenServer.call(server, {:send_to_lead, container_id, message})
  end

  @doc """
  Stops a container.
  """
  def stop_container(server, container_id) do
    GenServer.call(server, {:stop_container, container_id})
  end

  @doc """
  Lists all containers.
  """
  def list_containers(server) do
    GenServer.call(server, :list_containers)
  end

  @doc """
  Gets a container by ID.
  """
  def get_container(server, container_id) do
    GenServer.call(server, {:get_container, container_id})
  end

  # Server callbacks

  @impl true
  def init(opts) do
    state = %__MODULE__{
      runner: opts.runner,
      containers: %{},
      sandbox_refs: %{}
    }
    {:ok, state}
  end

  @impl true
  def handle_call({:spawn_worker, opts}, _from, state) do
    container = Container.new(
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      type: :worker,
      bead_id: Keyword.fetch!(opts, :bead_id)
    )

    prompt = build_worker_prompt(opts)

    run_opts = %{
      prompt: prompt,
      codebase_path: container.codebase_path,
      image: Keyword.get(opts, :image),
      resume_session: nil,
      env: Keyword.get(opts, :env, [])
    }

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))
        new_state = %{state |
          containers: Map.put(state.containers, container.id, started),
          sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:spawn_lead, opts}, _from, state) do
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
        new_state = %{state |
          containers: Map.put(state.containers, container.id, started),
          sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:spawn_image_builder, opts}, _from, state) do
    container = Container.new(
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      type: :image_builder,
      acceptance_criteria: Keyword.fetch!(opts, :acceptance_criteria)
    )

    prompt = build_image_builder_prompt(opts)

    run_opts = %{
      prompt: prompt,
      codebase_path: container.codebase_path,
      image: nil, # Image builder uses privileged base image
      resume_session: nil,
      env: Keyword.get(opts, :env, [])
    }

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))
        new_state = %{state |
          containers: Map.put(state.containers, container.id, started),
          sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:send_to_lead, container_id, message}, _from, state) do
    case Map.fetch(state.sandbox_refs, container_id) do
      {:ok, ref} ->
        result = state.runner.send_input(ref, message)
        {:reply, result, state}

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:stop_container, container_id}, _from, state) do
    case Map.fetch(state.sandbox_refs, container_id) do
      {:ok, ref} ->
        state.runner.stop(ref)

        new_state = %{state |
          containers: Map.update!(state.containers, container_id, fn c ->
            {:ok, terminated} = Container.terminate(c, :stopped)
            terminated
          end),
          sandbox_refs: Map.delete(state.sandbox_refs, container_id)
        }
        {:reply, :ok, new_state}

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call(:list_containers, _from, state) do
    {:reply, Map.values(state.containers), state}
  end

  @impl true
  def handle_call({:get_container, container_id}, _from, state) do
    case Map.fetch(state.containers, container_id) do
      {:ok, container} -> {:reply, {:ok, container}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  # Private functions

  defp build_worker_prompt(opts) do
    bead_id = Keyword.fetch!(opts, :bead_id)
    bead_title = Keyword.get(opts, :bead_title, "")

    """
    You are a worker agent. Your task is to complete bead #{bead_id}: #{bead_title}

    Use the beads CLI to update your progress and mark the bead complete when done.
    If you encounter missing tools, mark the bead as blocked with reason "need image update: <details>".
    """
  end

  defp build_image_builder_prompt(opts) do
    criteria = Keyword.fetch!(opts, :acceptance_criteria)

    """
    You are an image builder agent. Your task is to update the project's Docker image.

    Acceptance criteria: #{criteria}

    Steps:
    1. Analyze what tools are needed
    2. Update or create docker/orchestrator/Dockerfile
    3. Build the image
    4. Verify the acceptance criteria can be met
    """
  end

  defp ref_to_id(ref) when is_reference(ref) do
    ref |> :erlang.ref_to_list() |> to_string()
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add SandboxSupervisor for container lifecycle management"
```

---

## Phase 5: Scaling Logic

### Task 5.1: Create Scaler Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/scaler.ex`
- Test: `apps/orchestrator/test/orchestrator/scaler_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/scaler_test.exs`:
```elixir
defmodule Orchestrator.ScalerTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Scaler
  alias Orchestrator.Bead
  alias Orchestrator.Container

  describe "compute_needed_workers/3" do
    test "returns count of workers needed" do
      ready_beads = [
        %Bead{id: "bd-1", status: :pending, blocked_by: []},
        %Bead{id: "bd-2", status: :pending, blocked_by: []},
        %Bead{id: "bd-3", status: :pending, blocked_by: []}
      ]

      running_workers = [
        %Container{id: "w-1", type: :worker, status: :running}
      ]

      max_workers = 5

      assert 2 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "respects max_workers limit" do
      ready_beads = for i <- 1..10, do: %Bead{id: "bd-#{i}", status: :pending, blocked_by: []}
      running_workers = []
      max_workers = 3

      assert 3 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "returns 0 when no ready beads" do
      ready_beads = []
      running_workers = []
      max_workers = 5

      assert 0 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "returns 0 when at capacity" do
      ready_beads = [%Bead{id: "bd-1", status: :pending, blocked_by: []}]
      running_workers = for i <- 1..5, do: %Container{id: "w-#{i}", type: :worker, status: :running}
      max_workers = 5

      assert 0 == Scaler.compute_needed_workers(ready_beads, running_workers, max_workers)
    end

    test "excludes non-worker containers from count" do
      ready_beads = [
        %Bead{id: "bd-1", status: :pending, blocked_by: []},
        %Bead{id: "bd-2", status: :pending, blocked_by: []}
      ]

      containers = [
        %Container{id: "w-1", type: :worker, status: :running},
        %Container{id: "lead-1", type: :lead, status: :running}
      ]

      max_workers = 5

      # Lead doesn't count toward worker limit
      assert 1 == Scaler.compute_needed_workers(ready_beads, containers, max_workers)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/scaler_test.exs
```

Expected: FAIL - module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/scaler.ex`:
```elixir
defmodule Orchestrator.Scaler do
  @moduledoc """
  Computes how many worker containers to spawn based on ready beads.

  Formula:
    needed = min(ready_beads - running_workers, max_workers - running_workers)
  """

  alias Orchestrator.Bead
  alias Orchestrator.Container

  @doc """
  Computes how many new workers should be spawned.
  """
  @spec compute_needed_workers([Bead.t()], [Container.t()], non_neg_integer()) :: non_neg_integer()
  def compute_needed_workers(ready_beads, containers, max_workers) do
    ready_count = length(ready_beads)

    running_workers =
      containers
      |> Enum.filter(&(&1.type == :worker and &1.status == :running))
      |> length()

    available_slots = max_workers - running_workers
    unassigned_beads = ready_count - running_workers

    max(0, min(unassigned_beads, available_slots))
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/scaler_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add Scaler for computing worker spawn count"
```

---

## Phase 6: WebSocket Client for TUI

### Task 6.1: Create WebSocket Client Module

**Files:**
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/ws_client.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui/ws_client_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator_tui/test/orchestrator_tui/ws_client_test.exs`:
```elixir
defmodule OrchestratorTui.WsClientTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.WsClient

  describe "build_url/1" do
    test "builds WebSocket URL from options" do
      opts = [host: "localhost", port: 4000, project_id: "my-project"]
      assert "ws://localhost:4000/socket/websocket?project_id=my-project" = WsClient.build_url(opts)
    end

    test "uses defaults" do
      opts = [project_id: "test"]
      assert "ws://localhost:4000/socket/websocket?project_id=test" = WsClient.build_url(opts)
    end
  end

  describe "encode_message/2" do
    test "encodes Phoenix channel message" do
      msg = WsClient.encode_message("project:test", "chat", %{message: "hello"})
      decoded = Jason.decode!(msg)

      assert decoded["topic"] == "project:test"
      assert decoded["event"] == "chat"
      assert decoded["payload"]["message"] == "hello"
      assert decoded["ref"] != nil
    end
  end

  describe "decode_message/1" do
    test "decodes Phoenix channel response" do
      raw = Jason.encode!(%{
        "topic" => "project:test",
        "event" => "bead_updated",
        "payload" => %{"id" => "bd-1", "status" => "completed"}
      })

      assert {:ok, msg} = WsClient.decode_message(raw)
      assert msg.topic == "project:test"
      assert msg.event == "bead_updated"
      assert msg.payload["id"] == "bd-1"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator_tui/test/orchestrator_tui/ws_client_test.exs
```

Expected: FAIL - module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator_tui/lib/orchestrator_tui/ws_client.ex`:
```elixir
defmodule OrchestratorTui.WsClient do
  @moduledoc """
  WebSocket client for connecting TUI to Phoenix channels.
  """

  defmodule Message do
    @moduledoc false
    defstruct [:topic, :event, :payload, :ref]
  end

  @default_host "localhost"
  @default_port 4000

  @doc """
  Builds WebSocket URL from options.
  """
  @spec build_url(keyword()) :: String.t()
  def build_url(opts) do
    host = Keyword.get(opts, :host, @default_host)
    port = Keyword.get(opts, :port, @default_port)
    project_id = Keyword.fetch!(opts, :project_id)

    "ws://#{host}:#{port}/socket/websocket?project_id=#{project_id}"
  end

  @doc """
  Encodes a message for Phoenix channels.
  """
  @spec encode_message(String.t(), String.t(), map()) :: String.t()
  def encode_message(topic, event, payload) do
    Jason.encode!(%{
      "topic" => topic,
      "event" => event,
      "payload" => payload,
      "ref" => generate_ref()
    })
  end

  @doc """
  Encodes a join message for a channel.
  """
  @spec encode_join(String.t()) :: String.t()
  def encode_join(topic) do
    encode_message(topic, "phx_join", %{})
  end

  @doc """
  Decodes a Phoenix channel message.
  """
  @spec decode_message(String.t()) :: {:ok, Message.t()} | {:error, term()}
  def decode_message(raw) do
    case Jason.decode(raw) do
      {:ok, %{"topic" => topic, "event" => event, "payload" => payload} = data} ->
        {:ok, %Message{
          topic: topic,
          event: event,
          payload: payload,
          ref: data["ref"]
        }}

      {:ok, _} ->
        {:error, :invalid_format}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp generate_ref do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator_tui/test/orchestrator_tui/ws_client_test.exs
```

Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add WebSocket client for TUI-Phoenix communication"
```

---

### Task 6.2: Integrate WebSocket with TUI App

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`
- Add: `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`

**Step 1: Create Connection GenServer**

Create `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`:
```elixir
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
```

**Step 2: Commit**

```bash
git add -A
git commit -m "feat: add Connection GenServer for TUI WebSocket management"
```

---

## Phase 7: Wire Up Application

### Task 7.1: Update Orchestrator Application

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/application.ex`

**Step 1: Update application to start SandboxSupervisor**

Modify `apps/orchestrator/lib/orchestrator/application.ex`:
```elixir
defmodule Orchestrator.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    runner = Application.get_env(:orchestrator, :sandbox_runner, Orchestrator.Sandbox.MockRunner)

    children = [
      {Registry, keys: :unique, name: Orchestrator.ProjectRegistry},
      {Orchestrator.SandboxSupervisor, name: Orchestrator.SandboxSupervisor, runner: runner},
      {DynamicSupervisor, name: Orchestrator.ProjectsSupervisor, strategy: :one_for_one}
    ]

    opts = [strategy: :one_for_one, name: Orchestrator.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 2: Run all tests**

Run:
```bash
mix test
```

Expected: All tests pass

**Step 3: Commit**

```bash
git add -A
git commit -m "feat: wire SandboxSupervisor into application supervision tree"
```

---

## Summary

This plan implements:

1. **NDJSON Parser** - Parse streaming output from Claude Code
2. **Sandbox Runner** - Behaviour + mock + real Port-based implementation
3. **Container Types** - Lead, worker, image-builder with type-specific fields
4. **SandboxSupervisor** - Orchestrates container spawning and lifecycle
5. **Scaler** - Computes how many workers to spawn based on ready beads
6. **WebSocket Client** - TUI connection to Phoenix channels
7. **Application Wiring** - Integrate new components into supervision tree

**Not included (future work):**
- Actual WebSocket connection (needs `websocket_client` library integration)
- Lead agent idle timeout handling
- Image-builder Docker permission setup
- Bead retry tracking
- Container output streaming to TUI

---

## Testing the Implementation

After completing all tasks:

```bash
# Run all tests
mix test

# Start IEx to test manually
iex -S mix

# In IEx:
alias Orchestrator.SandboxSupervisor
alias Orchestrator.Sandbox.MockRunner

# Spawn a lead agent
{:ok, lead} = SandboxSupervisor.spawn_lead(
  Orchestrator.SandboxSupervisor,
  project_id: "test",
  codebase_path: "/tmp/test",
  initial_message: "Hello!"
)

# List containers
SandboxSupervisor.list_containers(Orchestrator.SandboxSupervisor)
```
