# Orchestrator Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build an Elixir-based orchestrator service that coordinates multiple Docker-sandboxed Claude Code instances using beads for task tracking.

**Architecture:** Phoenix umbrella app with three applications: `orchestrator` (core GenServers for container and beads management), `orchestrator_web` (Phoenix channels for WebSocket communication), and `orchestrator_tui` (term_ui terminal interface). Communication flows through Phoenix channels; all agent coordination happens via beads files.

**Tech Stack:** Elixir 1.19.5/OTP 28, Phoenix 1.7+, term_ui, file_system, Jason

---

## Phase 1: Project Setup

### Task 1.1: Create Umbrella Project

**Files:**
- Create: `mix.exs` (umbrella root)
- Create: `apps/` directory structure

**Step 1: Generate umbrella project**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1
mix new i_love_you_3000 --umbrella
```

Expected: Creates umbrella structure with `apps/` directory

**Step 2: Move into project and verify**

Run:
```bash
cd i_love_you_3000
mix deps.get
```

Expected: "All dependencies are up to date"

**Step 3: Commit**

```bash
git add -A
git commit -m "chore: initialize umbrella project structure"
```

---

### Task 1.2: Create Orchestrator Core App

**Files:**
- Create: `apps/orchestrator/mix.exs`
- Create: `apps/orchestrator/lib/orchestrator.ex`
- Create: `apps/orchestrator/lib/orchestrator/application.ex`

**Step 1: Generate orchestrator app**

Run:
```bash
cd apps
mix new orchestrator --sup
```

Expected: Creates supervised application in `apps/orchestrator/`

**Step 2: Add dependencies to apps/orchestrator/mix.exs**

Edit `apps/orchestrator/mix.exs` defp deps:
```elixir
defp deps do
  [
    {:jason, "~> 1.4"},
    {:file_system, "~> 1.0"}
  ]
end
```

**Step 3: Fetch dependencies**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000
mix deps.get
```

Expected: Downloads jason and file_system

**Step 4: Verify compilation**

Run:
```bash
mix compile
```

Expected: Compiles without errors

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add orchestrator core app with dependencies"
```

---

### Task 1.3: Create Phoenix Web App

**Files:**
- Create: `apps/orchestrator_web/` (Phoenix app structure)

**Step 1: Generate Phoenix app (no HTML, no Ecto)**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000/apps
mix phx.new orchestrator_web --no-html --no-ecto --no-mailer --no-dashboard --no-live
```

When prompted "Fetch and install dependencies?", answer: Y

Expected: Creates Phoenix app configured for API/channels only

**Step 2: Verify Phoenix starts**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000
mix phx.server
```

Expected: Server starts on http://localhost:4000

Press Ctrl+C to stop.

**Step 3: Commit**

```bash
git add -A
git commit -m "feat: add Phoenix web app for WebSocket channels"
```

---

### Task 1.4: Create TUI App

**Files:**
- Create: `apps/orchestrator_tui/mix.exs`
- Create: `apps/orchestrator_tui/lib/orchestrator_tui.ex`
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/application.ex`

**Step 1: Generate TUI app**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000/apps
mix new orchestrator_tui --sup
```

Expected: Creates supervised application

**Step 2: Add term_ui dependency to apps/orchestrator_tui/mix.exs**

Edit `apps/orchestrator_tui/mix.exs` defp deps:
```elixir
defp deps do
  [
    {:term_ui, "~> 0.2"},
    {:websocket_client, "~> 1.5"},
    {:jason, "~> 1.4"}
  ]
end
```

**Step 3: Fetch dependencies**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000
mix deps.get
```

Expected: Downloads term_ui and websocket_client

**Step 4: Verify compilation**

Run:
```bash
mix compile
```

Expected: Compiles without errors

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add TUI app with term_ui dependency"
```

---

## Phase 2: Core Data Structures & BeadsWatcher

### Task 2.1: Define Bead Struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/bead.ex`
- Test: `apps/orchestrator/test/orchestrator/bead_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/bead_test.exs`:
```elixir
defmodule Orchestrator.BeadTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Bead

  describe "from_json/1" do
    test "parses a bead from JSON map" do
      json = %{
        "id" => "bd-a1b2",
        "title" => "Implement auth",
        "status" => "pending",
        "blocked_by" => ["bd-c3d4"],
        "parent" => "bd-epic-1"
      }

      assert {:ok, bead} = Bead.from_json(json)
      assert bead.id == "bd-a1b2"
      assert bead.title == "Implement auth"
      assert bead.status == :pending
      assert bead.blocked_by == ["bd-c3d4"]
      assert bead.parent == "bd-epic-1"
    end

    test "handles in_progress status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "in_progress"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.status == :in_progress
    end

    test "handles completed status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "completed"}
      assert {:ok, bead} = Bead.from_json(json)
      assert bead.status == :completed
    end

    test "returns error for invalid status" do
      json = %{"id" => "bd-x", "title" => "Test", "status" => "invalid"}
      assert {:error, _} = Bead.from_json(json)
    end
  end

  describe "ready?/1" do
    test "returns true when pending with no blockers" do
      bead = %Bead{id: "bd-1", status: :pending, blocked_by: []}
      assert Bead.ready?(bead)
    end

    test "returns false when pending with blockers" do
      bead = %Bead{id: "bd-1", status: :pending, blocked_by: ["bd-2"]}
      refute Bead.ready?(bead)
    end

    test "returns false when in_progress" do
      bead = %Bead{id: "bd-1", status: :in_progress, blocked_by: []}
      refute Bead.ready?(bead)
    end

    test "returns false when completed" do
      bead = %Bead{id: "bd-1", status: :completed, blocked_by: []}
      refute Bead.ready?(bead)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000
mix test apps/orchestrator/test/orchestrator/bead_test.exs
```

Expected: FAIL - module Orchestrator.Bead not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/bead.ex`:
```elixir
defmodule Orchestrator.Bead do
  @moduledoc """
  Represents a bead (task) from the beads tracking system.
  """

  @type status :: :pending | :in_progress | :completed

  @type t :: %__MODULE__{
          id: String.t(),
          title: String.t(),
          status: status(),
          blocked_by: [String.t()],
          assigned_to: String.t() | nil,
          parent: String.t() | nil,
          project_id: String.t() | nil
        }

  defstruct [
    :id,
    :title,
    :status,
    :parent,
    :project_id,
    blocked_by: [],
    assigned_to: nil
  ]

  @status_map %{
    "pending" => :pending,
    "in_progress" => :in_progress,
    "completed" => :completed
  }

  @doc """
  Parses a bead from a JSON map.
  """
  @spec from_json(map()) :: {:ok, t()} | {:error, String.t()}
  def from_json(json) do
    with {:ok, status} <- parse_status(json["status"]) do
      {:ok,
       %__MODULE__{
         id: json["id"],
         title: json["title"],
         status: status,
         blocked_by: json["blocked_by"] || [],
         assigned_to: json["assigned_to"],
         parent: json["parent"],
         project_id: json["project_id"]
       }}
    end
  end

  defp parse_status(status) when is_binary(status) do
    case Map.fetch(@status_map, status) do
      {:ok, s} -> {:ok, s}
      :error -> {:error, "invalid status: #{status}"}
    end
  end

  defp parse_status(nil), do: {:ok, :pending}

  @doc """
  Returns true if the bead is ready to be worked on.
  A bead is ready if it's pending and has no blockers.
  """
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{status: :pending, blocked_by: []}), do: true
  def ready?(%__MODULE__{}), do: false
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/bead_test.exs
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add Bead struct with parsing and ready? logic"
```

---

### Task 2.2: Define Container Struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/container.ex`
- Test: `apps/orchestrator/test/orchestrator/container_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/container_test.exs`:
```elixir
defmodule Orchestrator.ContainerTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Container

  describe "new/1" do
    test "creates a container with defaults" do
      container = Container.new(project_id: "my-project", codebase_path: "/path/to/code")

      assert container.project_id == "my-project"
      assert container.codebase_path == "/path/to/code"
      assert container.status == :pending
      assert container.id != nil
      assert container.current_bead == nil
    end
  end

  describe "status transitions" do
    test "can transition from pending to running" do
      container = Container.new(project_id: "p1", codebase_path: "/code")
      assert {:ok, updated} = Container.start(container, "docker-123")
      assert updated.status == :running
      assert updated.docker_id == "docker-123"
    end

    test "can transition from running to idle" do
      container =
        Container.new(project_id: "p1", codebase_path: "/code")
        |> then(fn c -> %{c | status: :running, docker_id: "docker-123"} end)

      assert {:ok, updated} = Container.idle(container)
      assert updated.status == :idle
    end

    test "can transition to terminated" do
      container =
        Container.new(project_id: "p1", codebase_path: "/code")
        |> then(fn c -> %{c | status: :running, docker_id: "docker-123"} end)

      assert {:ok, updated} = Container.terminate(container, :completed)
      assert updated.status == :terminated
      assert updated.terminated_reason == :completed
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_test.exs
```

Expected: FAIL - module Orchestrator.Container not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/container.ex`:
```elixir
defmodule Orchestrator.Container do
  @moduledoc """
  Represents a Docker container running a Claude Code instance.
  """

  @type status :: :pending | :running | :idle | :terminated

  @type t :: %__MODULE__{
          id: String.t(),
          docker_id: String.t() | nil,
          project_id: String.t(),
          codebase_path: String.t(),
          status: status(),
          started_at: DateTime.t() | nil,
          current_bead: String.t() | nil,
          terminated_reason: atom() | nil
        }

  defstruct [
    :id,
    :docker_id,
    :project_id,
    :codebase_path,
    :started_at,
    :current_bead,
    :terminated_reason,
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
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_test.exs
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add Container struct with status transitions"
```

---

### Task 2.3: Implement BeadsWatcher GenServer

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/beads_watcher.ex`
- Test: `apps/orchestrator/test/orchestrator/beads_watcher_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/beads_watcher_test.exs`:
```elixir
defmodule Orchestrator.BeadsWatcherTest do
  use ExUnit.Case, async: false

  alias Orchestrator.BeadsWatcher
  alias Orchestrator.Bead

  @test_dir "/tmp/beads_watcher_test_#{:erlang.unique_integer([:positive])}"

  setup do
    File.rm_rf!(@test_dir)
    File.mkdir_p!(Path.join(@test_dir, ".beads"))
    on_exit(fn -> File.rm_rf!(@test_dir) end)
    {:ok, beads_dir: Path.join(@test_dir, ".beads")}
  end

  describe "start_link/1" do
    test "starts the watcher for a project", %{beads_dir: beads_dir} do
      assert {:ok, pid} =
               BeadsWatcher.start_link(
                 project_id: "test-project",
                 beads_dir: beads_dir,
                 name: :test_watcher
               )

      assert Process.alive?(pid)
      GenServer.stop(pid)
    end
  end

  describe "get_beads/1" do
    test "returns empty list when no beads file exists", %{beads_dir: beads_dir} do
      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_empty
        )

      assert [] = BeadsWatcher.get_beads(pid)
      GenServer.stop(pid)
    end

    test "parses beads from JSONL file", %{beads_dir: beads_dir} do
      # Write test beads file
      beads_file = Path.join(beads_dir, "issues.jsonl")

      content = """
      {"id":"bd-001","title":"First task","status":"pending","blocked_by":[]}
      {"id":"bd-002","title":"Second task","status":"in_progress","blocked_by":["bd-001"]}
      """

      File.write!(beads_file, content)

      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_parse
        )

      # Give it time to read the file
      Process.sleep(100)

      beads = BeadsWatcher.get_beads(pid)
      assert length(beads) == 2
      assert Enum.find(beads, &(&1.id == "bd-001"))
      assert Enum.find(beads, &(&1.id == "bd-002"))
      GenServer.stop(pid)
    end
  end

  describe "get_ready_beads/1" do
    test "returns only ready beads", %{beads_dir: beads_dir} do
      beads_file = Path.join(beads_dir, "issues.jsonl")

      content = """
      {"id":"bd-001","title":"Ready task","status":"pending","blocked_by":[]}
      {"id":"bd-002","title":"Blocked task","status":"pending","blocked_by":["bd-001"]}
      {"id":"bd-003","title":"In progress","status":"in_progress","blocked_by":[]}
      """

      File.write!(beads_file, content)

      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_ready
        )

      Process.sleep(100)

      ready = BeadsWatcher.get_ready_beads(pid)
      assert length(ready) == 1
      assert hd(ready).id == "bd-001"
      GenServer.stop(pid)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/beads_watcher_test.exs
```

Expected: FAIL - module Orchestrator.BeadsWatcher not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/beads_watcher.ex`:
```elixir
defmodule Orchestrator.BeadsWatcher do
  @moduledoc """
  Watches a project's .beads/ directory for changes and maintains
  current bead state.
  """

  use GenServer
  require Logger

  alias Orchestrator.Bead

  defstruct [:project_id, :beads_dir, :watcher_pid, beads: %{}]

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Returns all beads for this project.
  """
  @spec get_beads(GenServer.server()) :: [Bead.t()]
  def get_beads(server) do
    GenServer.call(server, :get_beads)
  end

  @doc """
  Returns beads that are ready to be worked on.
  """
  @spec get_ready_beads(GenServer.server()) :: [Bead.t()]
  def get_ready_beads(server) do
    GenServer.call(server, :get_ready_beads)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    beads_dir = Keyword.fetch!(opts, :beads_dir)

    state = %__MODULE__{
      project_id: project_id,
      beads_dir: beads_dir
    }

    # Start file watcher
    {:ok, watcher_pid} = FileSystem.start_link(dirs: [beads_dir])
    FileSystem.subscribe(watcher_pid)

    state = %{state | watcher_pid: watcher_pid}

    # Initial load
    state = load_beads(state)

    {:ok, state}
  end

  @impl true
  def handle_call(:get_beads, _from, state) do
    beads = Map.values(state.beads)
    {:reply, beads, state}
  end

  @impl true
  def handle_call(:get_ready_beads, _from, state) do
    ready =
      state.beads
      |> Map.values()
      |> Enum.filter(&Bead.ready?/1)

    {:reply, ready, state}
  end

  @impl true
  def handle_info({:file_event, _watcher_pid, {path, _events}}, state) do
    if String.ends_with?(path, ".jsonl") do
      {:noreply, load_beads(state)}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:file_event, _watcher_pid, :stop}, state) do
    {:noreply, state}
  end

  # Private functions

  defp load_beads(state) do
    beads_file = Path.join(state.beads_dir, "issues.jsonl")

    beads =
      if File.exists?(beads_file) do
        beads_file
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.reduce(%{}, fn line, acc ->
          case Jason.decode(line) do
            {:ok, json} ->
              case Bead.from_json(json) do
                {:ok, bead} -> Map.put(acc, bead.id, bead)
                {:error, _} -> acc
              end

            {:error, _} ->
              acc
          end
        end)
      else
        %{}
      end

    %{state | beads: beads}
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/beads_watcher_test.exs
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add BeadsWatcher GenServer for monitoring .beads/ directory"
```

---

### Task 2.4: Implement ContainerMgr GenServer (Core Logic)

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/container_mgr.ex`
- Test: `apps/orchestrator/test/orchestrator/container_mgr_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/container_mgr_test.exs`:
```elixir
defmodule Orchestrator.ContainerMgrTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ContainerMgr
  alias Orchestrator.Container

  describe "start_link/1" do
    test "starts the container manager" do
      assert {:ok, pid} = ContainerMgr.start_link(name: :test_container_mgr)
      assert Process.alive?(pid)
      GenServer.stop(pid)
    end
  end

  describe "spawn_container/2" do
    test "creates a new container record" do
      {:ok, pid} = ContainerMgr.start_link(name: :test_cm_spawn)

      assert {:ok, container} =
               ContainerMgr.spawn_container(pid,
                 project_id: "test-project",
                 codebase_path: "/path/to/code"
               )

      assert container.project_id == "test-project"
      assert container.status == :pending
      GenServer.stop(pid)
    end
  end

  describe "list_containers/1" do
    test "returns all containers" do
      {:ok, pid} = ContainerMgr.start_link(name: :test_cm_list)

      {:ok, _c1} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code1")

      {:ok, _c2} =
        ContainerMgr.spawn_container(pid, project_id: "p2", codebase_path: "/code2")

      containers = ContainerMgr.list_containers(pid)
      assert length(containers) == 2
      GenServer.stop(pid)
    end
  end

  describe "get_container/2" do
    test "returns container by id" do
      {:ok, pid} = ContainerMgr.start_link(name: :test_cm_get)

      {:ok, container} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code")

      assert {:ok, found} = ContainerMgr.get_container(pid, container.id)
      assert found.id == container.id
      GenServer.stop(pid)
    end

    test "returns error for unknown id" do
      {:ok, pid} = ContainerMgr.start_link(name: :test_cm_get_unknown)
      assert {:error, :not_found} = ContainerMgr.get_container(pid, "unknown-id")
      GenServer.stop(pid)
    end
  end

  describe "update_container_status/3" do
    test "updates container status" do
      {:ok, pid} = ContainerMgr.start_link(name: :test_cm_update)

      {:ok, container} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code")

      assert :ok =
               ContainerMgr.update_container_status(pid, container.id, :running,
                 docker_id: "docker-123"
               )

      {:ok, updated} = ContainerMgr.get_container(pid, container.id)
      assert updated.status == :running
      assert updated.docker_id == "docker-123"
      GenServer.stop(pid)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_mgr_test.exs
```

Expected: FAIL - module Orchestrator.ContainerMgr not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/container_mgr.ex`:
```elixir
defmodule Orchestrator.ContainerMgr do
  @moduledoc """
  Manages Docker containers running Claude Code instances.
  This module handles the container lifecycle tracking.
  Actual Docker operations are delegated to the Docker client.
  """

  use GenServer
  require Logger

  alias Orchestrator.Container

  defstruct containers: %{}, docker_client: nil

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    docker_client = Keyword.get(opts, :docker_client)
    GenServer.start_link(__MODULE__, %{docker_client: docker_client}, name: name)
  end

  @doc """
  Creates a new container (does not start Docker yet).
  """
  @spec spawn_container(GenServer.server(), keyword()) :: {:ok, Container.t()}
  def spawn_container(server, opts) do
    GenServer.call(server, {:spawn_container, opts})
  end

  @doc """
  Lists all containers.
  """
  @spec list_containers(GenServer.server()) :: [Container.t()]
  def list_containers(server) do
    GenServer.call(server, :list_containers)
  end

  @doc """
  Gets a container by ID.
  """
  @spec get_container(GenServer.server(), String.t()) ::
          {:ok, Container.t()} | {:error, :not_found}
  def get_container(server, container_id) do
    GenServer.call(server, {:get_container, container_id})
  end

  @doc """
  Updates a container's status.
  """
  @spec update_container_status(GenServer.server(), String.t(), atom(), keyword()) ::
          :ok | {:error, term()}
  def update_container_status(server, container_id, status, opts \\ []) do
    GenServer.call(server, {:update_status, container_id, status, opts})
  end

  # Server callbacks

  @impl true
  def init(opts) do
    state = %__MODULE__{
      containers: %{},
      docker_client: opts[:docker_client]
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:spawn_container, opts}, _from, state) do
    container = Container.new(opts)
    new_state = %{state | containers: Map.put(state.containers, container.id, container)}
    {:reply, {:ok, container}, new_state}
  end

  @impl true
  def handle_call(:list_containers, _from, state) do
    {:reply, Map.values(state.containers), state}
  end

  @impl true
  def handle_call({:get_container, id}, _from, state) do
    case Map.fetch(state.containers, id) do
      {:ok, container} -> {:reply, {:ok, container}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:update_status, id, status, opts}, _from, state) do
    case Map.fetch(state.containers, id) do
      {:ok, container} ->
        updated =
          case status do
            :running ->
              docker_id = Keyword.get(opts, :docker_id)
              {:ok, c} = Container.start(container, docker_id)
              c

            :idle ->
              {:ok, c} = Container.idle(container)
              c

            :terminated ->
              reason = Keyword.get(opts, :reason, :unknown)
              {:ok, c} = Container.terminate(container, reason)
              c
          end

        new_state = %{state | containers: Map.put(state.containers, id, updated)}
        {:reply, :ok, new_state}

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator/test/orchestrator/container_mgr_test.exs
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add ContainerMgr GenServer for container lifecycle tracking"
```

---

## Phase 3: Phoenix Channels

### Task 3.1: Create Project Channel

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web/channels/user_socket.ex`
- Create: `apps/orchestrator_web/lib/orchestrator_web/channels/project_channel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web/channels/project_channel_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator_web/test/orchestrator_web/channels/project_channel_test.exs`:
```elixir
defmodule OrchestratorWeb.ProjectChannelTest do
  use OrchestratorWeb.ChannelCase

  alias OrchestratorWeb.ProjectChannel

  setup do
    {:ok, _, socket} =
      OrchestratorWeb.UserSocket
      |> socket("user_id", %{some: :assign})
      |> subscribe_and_join(ProjectChannel, "project:test-project")

    %{socket: socket}
  end

  test "ping replies with status ok", %{socket: socket} do
    ref = push(socket, "ping", %{})
    assert_reply ref, :ok, %{message: "pong"}
  end

  test "broadcasts bead_updated events", %{socket: socket} do
    broadcast_from!(socket, "bead_updated", %{bead: %{id: "bd-001", status: "completed"}})
    assert_push "bead_updated", %{bead: %{id: "bd-001"}}
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator_web/test/orchestrator_web/channels/project_channel_test.exs
```

Expected: FAIL - various channel setup issues

**Step 3: Configure user socket**

Edit `apps/orchestrator_web/lib/orchestrator_web/channels/user_socket.ex`:
```elixir
defmodule OrchestratorWeb.UserSocket do
  use Phoenix.Socket

  channel "project:*", OrchestratorWeb.ProjectChannel
  channel "agent:*", OrchestratorWeb.AgentChannel

  @impl true
  def connect(_params, socket, _connect_info) do
    {:ok, socket}
  end

  @impl true
  def id(_socket), do: nil
end
```

**Step 4: Create project channel**

Create `apps/orchestrator_web/lib/orchestrator_web/channels/project_channel.ex`:
```elixir
defmodule OrchestratorWeb.ProjectChannel do
  use OrchestratorWeb, :channel

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    {:ok, assign(socket, :project_id, project_id)}
  end

  @impl true
  def handle_in("ping", _payload, socket) do
    {:reply, {:ok, %{message: "pong"}}, socket}
  end

  @impl true
  def handle_in("spawn_agent", payload, socket) do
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
```

**Step 5: Create channel case helper if not exists**

Check if `apps/orchestrator_web/test/support/channel_case.ex` exists. If not, ensure it's properly set up by Phoenix generator. Usually Phoenix creates this.

**Step 6: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator_web/test/orchestrator_web/channels/project_channel_test.exs
```

Expected: All tests pass

**Step 7: Commit**

```bash
git add -A
git commit -m "feat: add ProjectChannel for real-time project updates"
```

---

### Task 3.2: Create Agent Channel

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web/channels/agent_channel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web/channels/agent_channel_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator_web/test/orchestrator_web/channels/agent_channel_test.exs`:
```elixir
defmodule OrchestratorWeb.AgentChannelTest do
  use OrchestratorWeb.ChannelCase

  alias OrchestratorWeb.AgentChannel

  setup do
    {:ok, _, socket} =
      OrchestratorWeb.UserSocket
      |> socket("user_id", %{})
      |> subscribe_and_join(AgentChannel, "agent:agent-123")

    %{socket: socket}
  end

  test "receives agent output broadcasts", %{socket: socket} do
    broadcast_from!(socket, "output", %{line: "Reading file..."})
    assert_push "output", %{line: "Reading file..."}
  end

  test "can send command to agent", %{socket: socket} do
    ref = push(socket, "command", %{"cmd" => "status"})
    assert_reply ref, :ok, _
  end
end
```

**Step 2: Run test to verify it fails**

Run:
```bash
mix test apps/orchestrator_web/test/orchestrator_web/channels/agent_channel_test.exs
```

Expected: FAIL - module OrchestratorWeb.AgentChannel not found

**Step 3: Create agent channel**

Create `apps/orchestrator_web/lib/orchestrator_web/channels/agent_channel.ex`:
```elixir
defmodule OrchestratorWeb.AgentChannel do
  use OrchestratorWeb, :channel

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
```

**Step 4: Run test to verify it passes**

Run:
```bash
mix test apps/orchestrator_web/test/orchestrator_web/channels/agent_channel_test.exs
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add AgentChannel for agent-specific communication"
```

---

## Phase 4: TUI Foundation

### Task 4.1: Create Basic TUI App Structure

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/application.ex`
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`

**Step 1: Explore term_ui API**

First, read term_ui documentation to understand the API:
```bash
mix hex.docs fetch term_ui
```

**Step 2: Create main TUI app module**

Create `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`:
```elixir
defmodule OrchestratorTui.App do
  @moduledoc """
  Main TUI application using term_ui.
  Implements Elm Architecture: init/update/view
  """

  @behaviour TermUi.App

  alias OrchestratorTui.Panels.{AgentsPanel, BeadsPanel, DetailPanel}

  defstruct [
    :active_panel,
    :agents,
    :beads,
    :selected_agent,
    :selected_bead,
    :input_mode,
    :input_buffer
  ]

  @impl true
  def init(_args) do
    %__MODULE__{
      active_panel: :agents,
      agents: [],
      beads: [],
      selected_agent: nil,
      selected_bead: nil,
      input_mode: :chat,
      input_buffer: ""
    }
  end

  @impl true
  def update(model, msg) do
    case msg do
      {:key, :tab} ->
        next_panel =
          case model.active_panel do
            :agents -> :beads
            :beads -> :detail
            :detail -> :agents
          end

        %{model | active_panel: next_panel}

      {:key, ?j} ->
        # Navigate down in current panel
        model

      {:key, ?k} ->
        # Navigate up in current panel
        model

      {:key, ?q} ->
        # Quit
        TermUi.stop()
        model

      {:agents_updated, agents} ->
        %{model | agents: agents}

      {:beads_updated, beads} ->
        %{model | beads: beads}

      _ ->
        model
    end
  end

  @impl true
  def view(model) do
    import TermUi.Elements

    split_pane direction: :horizontal do
      # Left side: Agents and Beads
      split_pane direction: :vertical, size: 30 do
        panel title: "AGENTS", active: model.active_panel == :agents do
          text("Agent list placeholder")
        end

        panel title: "BEADS", active: model.active_panel == :beads do
          text("Beads list placeholder")
        end
      end

      # Right side: Detail
      panel title: "DETAIL", active: model.active_panel == :detail do
        text("Detail placeholder")
      end
    end
  end
end
```

**Step 3: Update application.ex to not auto-start TUI**

Edit `apps/orchestrator_tui/lib/orchestrator_tui/application.ex`:
```elixir
defmodule OrchestratorTui.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      # TUI is started manually via OrchestratorTui.start/0
    ]

    opts = [strategy: :one_for_one, name: OrchestratorTui.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 4: Add start function to main module**

Edit `apps/orchestrator_tui/lib/orchestrator_tui.ex`:
```elixir
defmodule OrchestratorTui do
  @moduledoc """
  Terminal UI for the orchestrator.
  """

  def start do
    TermUi.start(OrchestratorTui.App)
  end
end
```

**Step 5: Verify compilation**

Run:
```bash
mix compile
```

Expected: Compiles without errors (may have warnings about term_ui API if we guessed wrong)

**Step 6: Commit**

```bash
git add -A
git commit -m "feat: add basic TUI structure with term_ui"
```

---

## Phase 5: Integration

### Task 5.1: Wire Up Supervision Tree

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/application.ex`
- Create: `apps/orchestrator/lib/orchestrator/project_supervisor.ex`

**Step 1: Create project supervisor**

Create `apps/orchestrator/lib/orchestrator/project_supervisor.ex`:
```elixir
defmodule Orchestrator.ProjectSupervisor do
  @moduledoc """
  Supervises all components for a single project:
  - BeadsWatcher
  - Project-specific state
  """

  use Supervisor

  def start_link(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    Supervisor.start_link(__MODULE__, opts, name: via_tuple(project_id))
  end

  defp via_tuple(project_id) do
    {:via, Registry, {Orchestrator.ProjectRegistry, project_id}}
  end

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    beads_dir = Keyword.fetch!(opts, :beads_dir)

    children = [
      {Orchestrator.BeadsWatcher,
       project_id: project_id,
       beads_dir: beads_dir,
       name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :beads_watcher}}}}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
```

**Step 2: Update application.ex**

Edit `apps/orchestrator/lib/orchestrator/application.ex`:
```elixir
defmodule Orchestrator.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Registry, keys: :unique, name: Orchestrator.ProjectRegistry},
      {Orchestrator.ContainerMgr, name: Orchestrator.ContainerMgr},
      {DynamicSupervisor, name: Orchestrator.ProjectsSupervisor, strategy: :one_for_one}
    ]

    opts = [strategy: :one_for_one, name: Orchestrator.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 3: Add helper to start project**

Edit `apps/orchestrator/lib/orchestrator.ex`:
```elixir
defmodule Orchestrator do
  @moduledoc """
  Main interface for the orchestrator.
  """

  @doc """
  Starts monitoring a project.
  """
  def start_project(project_id, codebase_path) do
    beads_dir = Path.join(codebase_path, ".beads")

    DynamicSupervisor.start_child(
      Orchestrator.ProjectsSupervisor,
      {Orchestrator.ProjectSupervisor, project_id: project_id, beads_dir: beads_dir}
    )
  end

  @doc """
  Gets the BeadsWatcher for a project.
  """
  def get_beads_watcher(project_id) do
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :beads_watcher}) do
      [{pid, _}] -> {:ok, pid}
      [] -> {:error, :not_found}
    end
  end
end
```

**Step 4: Run all tests**

Run:
```bash
mix test
```

Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: wire up supervision tree with project registry"
```

---

### Task 5.2: Create Docker Client Behaviour

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/docker/client.ex`
- Create: `apps/orchestrator/lib/orchestrator/docker/mock_client.ex`

**Step 1: Define client behaviour**

Create `apps/orchestrator/lib/orchestrator/docker/client.ex`:
```elixir
defmodule Orchestrator.Docker.Client do
  @moduledoc """
  Behaviour for Docker client implementations.
  """

  @type container_opts :: %{
          image: String.t(),
          mounts: [{String.t(), String.t()}],
          env: [{String.t(), String.t()}],
          network: String.t() | nil
        }

  @callback create_container(container_opts()) ::
              {:ok, String.t()} | {:error, term()}

  @callback start_container(String.t()) ::
              :ok | {:error, term()}

  @callback stop_container(String.t()) ::
              :ok | {:error, term()}

  @callback remove_container(String.t()) ::
              :ok | {:error, term()}

  @callback get_logs(String.t(), keyword()) ::
              {:ok, String.t()} | {:error, term()}
end
```

**Step 2: Create mock client for testing**

Create `apps/orchestrator/lib/orchestrator/docker/mock_client.ex`:
```elixir
defmodule Orchestrator.Docker.MockClient do
  @moduledoc """
  Mock Docker client for testing.
  """

  @behaviour Orchestrator.Docker.Client

  @impl true
  def create_container(_opts) do
    container_id = "mock-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    {:ok, container_id}
  end

  @impl true
  def start_container(_container_id) do
    :ok
  end

  @impl true
  def stop_container(_container_id) do
    :ok
  end

  @impl true
  def remove_container(_container_id) do
    :ok
  end

  @impl true
  def get_logs(_container_id, _opts) do
    {:ok, "Mock logs"}
  end
end
```

**Step 3: Commit**

```bash
git add -A
git commit -m "feat: add Docker client behaviour and mock implementation"
```

---

## Next Steps (Future Tasks)

The following are documented for future implementation:

1. **Real Docker Client** - Implement actual Docker API calls
2. **WebSocket Client in TUI** - Connect TUI to Phoenix channels
3. **Agent Spawning Logic** - Wire ContainerMgr to actually spawn containers
4. **Scaling Logic** - Auto-spawn based on ready beads count
5. **Chat Routing** - Route user messages to lead agent
6. **Container Output Streaming** - Stream Docker logs to TUI

---

## Testing the Foundation

After completing Phase 1-5, verify the foundation works:

```bash
# Start an IEx session
cd /home/stag/src/projects/i-love-you-3000/.worktrees/orchestrator-v1/i_love_you_3000
iex -S mix

# In IEx:
# Start a project
Orchestrator.start_project("test", "/tmp/test-project")

# Check it's registered
Orchestrator.get_beads_watcher("test")

# Start the TUI (in a separate terminal)
# OrchestratorTui.start()
```
