# Pipeline Execution Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Enable users to execute DAG pipelines from design documents with visual progress, checkpoints, and intelligent error handling.

**Architecture:** PipelineExecutor GenServer orchestrates execution, spawning agents via SandboxSupervisor, tracking state in pipeline-runs.json, and broadcasting progress via PubSub. Fan-out delegates to existing BeadsCoordinator.

**Tech Stack:** Elixir/Phoenix LiveView, GenServer, PubSub, JSON persistence

---

## Task 1: Extend AgentConfig with Pipeline Fields

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/agent_config.ex`
- Modify: `apps/orchestrator/test/orchestrator/agent_config_test.exs`

**Step 1: Write the failing test for requires_approval field**

In `apps/orchestrator/test/orchestrator/agent_config_test.exs`, add to the "load/2" describe block:

```elixir
test "loads agent config with requires_approval field", %{project_path: project_path} do
  config_path = Path.join([project_path, ".i-love-you-3000", "agents", "checkpoint-agent.json"])
  File.write!(config_path, ~s|{
    "name": "checkpoint-agent",
    "type": "worker",
    "skills": [],
    "requires_approval": true
  }|)

  assert {:ok, config} = AgentConfig.load("checkpoint-agent", project_path)
  assert config.requires_approval == true
end

test "loads agent config with on_failure_prompt field", %{project_path: project_path} do
  config_path = Path.join([project_path, ".i-love-you-3000", "agents", "retry-agent.json"])
  File.write!(config_path, ~s|{
    "name": "retry-agent",
    "type": "worker",
    "skills": [],
    "on_failure_prompt": "Evaluate the error and decide: retry or pause"
  }|)

  assert {:ok, config} = AgentConfig.load("retry-agent", project_path)
  assert config.on_failure_prompt == "Evaluate the error and decide: retry or pause"
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace
```

Expected: FAIL - `requires_approval` and `on_failure_prompt` fields not in struct

**Step 3: Update AgentConfig struct and from_map/to_map**

In `apps/orchestrator/lib/orchestrator/agent_config.ex`:

Update the type spec and struct (around line 8-15):

```elixir
@type t :: %__MODULE__{
        name: String.t(),
        type: :lead | :worker | :image_builder,
        system_prompt: String.t() | nil,
        skills: [String.t()],
        requires_approval: boolean(),
        on_failure_prompt: String.t() | nil
      }

defstruct [:name, :type, :system_prompt, :on_failure_prompt, skills: [], requires_approval: false]
```

Update `from_map/1` (around line 104-111):

```elixir
defp from_map(data) do
  %__MODULE__{
    name: data["name"],
    type: String.to_existing_atom(data["type"]),
    system_prompt: data["system_prompt"],
    skills: data["skills"] || [],
    requires_approval: data["requires_approval"] || false,
    on_failure_prompt: data["on_failure_prompt"]
  }
end
```

Update `to_map/1` (around line 113-120):

```elixir
defp to_map(%__MODULE__{} = config) do
  map = %{
    "name" => config.name,
    "type" => Atom.to_string(config.type),
    "system_prompt" => config.system_prompt,
    "skills" => config.skills
  }

  map = if config.requires_approval, do: Map.put(map, "requires_approval", true), else: map
  map = if config.on_failure_prompt, do: Map.put(map, "on_failure_prompt", config.on_failure_prompt), else: map
  map
end
```

**Step 4: Run test to verify it passes**

```bash
mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace
```

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/agent_config.ex apps/orchestrator/test/orchestrator/agent_config_test.exs
git commit -m "feat(agent_config): add requires_approval and on_failure_prompt fields"
```

---

## Task 2: Create PipelineRuns Persistence Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/pipeline_runs.ex`
- Create: `apps/orchestrator/test/orchestrator/pipeline_runs_test.exs`

**Step 1: Write the failing test for PipelineRuns**

Create `apps/orchestrator/test/orchestrator/pipeline_runs_test.exs`:

```elixir
defmodule Orchestrator.PipelineRunsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineRuns

  @test_project System.tmp_dir!() |> Path.join("pipeline_runs_test_#{:rand.uniform(10000)}")

  setup do
    File.mkdir_p!(Path.join(@test_project, ".i-love-you-3000"))
    on_exit(fn -> File.rm_rf!(@test_project) end)
    %{project_path: @test_project}
  end

  describe "create/3" do
    test "creates a new pipeline run", %{project_path: project_path} do
      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test-design.md", max_workers: 3)

      assert run.id =~ ~r/^run-/
      assert run.design_doc == "docs/plans/test-design.md"
      assert run.status == :running
      assert run.current_node == nil
      assert run.completed_nodes == []
      assert run.max_workers == 3
    end
  end

  describe "get/2" do
    test "retrieves a pipeline run by id", %{project_path: project_path} do
      {:ok, created} = PipelineRuns.create(project_path, "docs/plans/test.md", [])
      {:ok, retrieved} = PipelineRuns.get(project_path, created.id)

      assert retrieved.id == created.id
      assert retrieved.design_doc == "docs/plans/test.md"
    end

    test "returns error for missing run", %{project_path: project_path} do
      assert {:error, :not_found} = PipelineRuns.get(project_path, "run-nonexistent")
    end
  end

  describe "update/3" do
    test "updates pipeline run fields", %{project_path: project_path} do
      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test.md", [])

      {:ok, updated} = PipelineRuns.update(project_path, run.id, %{
        current_node: "write-plan",
        completed_nodes: ["brainstorming"]
      })

      assert updated.current_node == "write-plan"
      assert updated.completed_nodes == ["brainstorming"]
    end
  end

  describe "list_available_designs/1" do
    test "returns design docs not yet run", %{project_path: project_path} do
      # Create docs/plans with design files
      plans_dir = Path.join(project_path, "docs/plans")
      File.mkdir_p!(plans_dir)
      File.write!(Path.join(plans_dir, "2026-01-19-feature-a-design.md"), "# Feature A")
      File.write!(Path.join(plans_dir, "2026-01-19-feature-b-design.md"), "# Feature B")
      File.write!(Path.join(plans_dir, "2026-01-19-feature-c-implementation.md"), "# Impl")

      # Run one of them
      PipelineRuns.create(project_path, "docs/plans/2026-01-19-feature-a-design.md", [])

      available = PipelineRuns.list_available_designs(project_path)

      assert length(available) == 1
      assert "docs/plans/2026-01-19-feature-b-design.md" in available
    end
  end
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_runs_test.exs --trace
```

Expected: FAIL - module PipelineRuns not found

**Step 3: Implement PipelineRuns module**

Create `apps/orchestrator/lib/orchestrator/pipeline_runs.ex`:

```elixir
defmodule Orchestrator.PipelineRuns do
  @moduledoc """
  Manages pipeline run persistence in .i-love-you-3000/pipeline-runs.json
  """

  @runs_file "pipeline-runs.json"

  defmodule Run do
    @type t :: %__MODULE__{
            id: String.t(),
            design_doc: String.t(),
            started_at: DateTime.t(),
            status: :running | :paused | :completed | :failed,
            current_node: String.t() | nil,
            completed_nodes: [String.t()],
            max_workers: non_neg_integer()
          }

    defstruct [:id, :design_doc, :started_at, :current_node,
               status: :running, completed_nodes: [], max_workers: 3]
  end

  @doc """
  Creates a new pipeline run.
  """
  @spec create(String.t(), String.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def create(project_path, design_doc, opts) do
    run = %Run{
      id: "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}",
      design_doc: design_doc,
      started_at: DateTime.utc_now(),
      status: :running,
      max_workers: Keyword.get(opts, :max_workers, 3)
    }

    runs = load_runs(project_path)
    runs = [run | runs]
    :ok = save_runs(project_path, runs)

    {:ok, run}
  end

  @doc """
  Gets a pipeline run by ID.
  """
  @spec get(String.t(), String.t()) :: {:ok, Run.t()} | {:error, :not_found}
  def get(project_path, run_id) do
    runs = load_runs(project_path)

    case Enum.find(runs, &(&1.id == run_id)) do
      nil -> {:error, :not_found}
      run -> {:ok, run}
    end
  end

  @doc """
  Updates a pipeline run.
  """
  @spec update(String.t(), String.t(), map()) :: {:ok, Run.t()} | {:error, :not_found}
  def update(project_path, run_id, changes) do
    runs = load_runs(project_path)

    case Enum.find_index(runs, &(&1.id == run_id)) do
      nil ->
        {:error, :not_found}

      index ->
        run = Enum.at(runs, index)
        updated = struct(run, Map.to_list(changes))
        runs = List.replace_at(runs, index, updated)
        :ok = save_runs(project_path, runs)
        {:ok, updated}
    end
  end

  @doc """
  Lists design docs that haven't been run through the pipeline.
  """
  @spec list_available_designs(String.t()) :: [String.t()]
  def list_available_designs(project_path) do
    runs = load_runs(project_path)
    used_docs = MapSet.new(runs, & &1.design_doc)

    plans_dir = Path.join(project_path, "docs/plans")

    case File.ls(plans_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, "-design.md"))
        |> Enum.map(&"docs/plans/#{&1}")
        |> Enum.reject(&(&1 in used_docs))

      {:error, _} ->
        []
    end
  end

  # Private

  defp runs_path(project_path) do
    Path.join([project_path, ".i-love-you-3000", @runs_file])
  end

  defp load_runs(project_path) do
    path = runs_path(project_path)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"runs" => runs}} -> Enum.map(runs, &run_from_map/1)
          _ -> []
        end

      {:error, _} ->
        []
    end
  end

  defp save_runs(project_path, runs) do
    path = runs_path(project_path)
    dir = Path.dirname(path)
    File.mkdir_p!(dir)

    content = Jason.encode!(%{"runs" => Enum.map(runs, &run_to_map/1)}, pretty: true)
    File.write!(path, content)
  end

  defp run_from_map(data) do
    %Run{
      id: data["id"],
      design_doc: data["design_doc"],
      started_at: parse_datetime(data["started_at"]),
      status: String.to_existing_atom(data["status"]),
      current_node: data["current_node"],
      completed_nodes: data["completed_nodes"] || [],
      max_workers: data["max_workers"] || 3
    }
  end

  defp run_to_map(%Run{} = run) do
    %{
      "id" => run.id,
      "design_doc" => run.design_doc,
      "started_at" => DateTime.to_iso8601(run.started_at),
      "status" => Atom.to_string(run.status),
      "current_node" => run.current_node,
      "completed_nodes" => run.completed_nodes,
      "max_workers" => run.max_workers
    }
  end

  defp parse_datetime(nil), do: nil
  defp parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end
end
```

**Step 4: Run test to verify it passes**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_runs_test.exs --trace
```

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_runs.ex apps/orchestrator/test/orchestrator/pipeline_runs_test.exs
git commit -m "feat(pipeline_runs): add persistence module for pipeline run tracking"
```

---

## Task 3: Create PipelineExecutor GenServer

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Create: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test for PipelineExecutor start**

Create `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`:

```elixir
defmodule Orchestrator.PipelineExecutorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineExecutor
  alias Orchestrator.PipelineRuns
  alias OrchestratorWeb.DAG

  @test_project System.tmp_dir!() |> Path.join("pipeline_executor_test_#{:rand.uniform(10000)}")

  setup do
    # Create project structure
    File.mkdir_p!(Path.join([@test_project, ".i-love-you-3000", "agents"]))
    File.mkdir_p!(Path.join(@test_project, "docs/plans"))

    # Create a simple DAG
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test-agent"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }
    DAG.save(@test_project, dag)

    # Create agent config
    File.write!(
      Path.join([@test_project, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create design doc
    File.write!(
      Path.join(@test_project, "docs/plans/2026-01-19-test-design.md"),
      "# Test Design\n\nThis is a test."
    )

    on_exit(fn -> File.rm_rf!(@test_project) end)
    %{project_path: @test_project}
  end

  describe "start_link/1" do
    test "starts pipeline executor and creates run record", %{project_path: project_path} do
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md",
        max_workers: 2
      )

      assert Process.alive?(pid)

      state = PipelineExecutor.get_state(pid)
      assert state.design_doc == "docs/plans/2026-01-19-test-design.md"
      assert state.status == :running
      assert state.current_node == "step-1"
    end
  end

  describe "get_state/1" do
    test "returns current pipeline state", %{project_path: project_path} do
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

      state = PipelineExecutor.get_state(pid)

      assert state.run_id =~ ~r/^run-/
      assert state.current_node == "step-1"
      assert state.completed_nodes == []
      assert state.status == :running
    end
  end
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace
```

Expected: FAIL - module PipelineExecutor not found

**Step 3: Implement PipelineExecutor (initial version)**

Create `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`:

```elixir
defmodule Orchestrator.PipelineExecutor do
  @moduledoc """
  Executes a DAG pipeline from a design document.

  Spawns agents for each node, handles checkpoints, coordinates fan-out/fan-in.
  """

  use GenServer
  require Logger

  alias Orchestrator.{AgentConfig, PipelineRuns, SandboxSupervisor}
  alias OrchestratorWeb.DAG

  defstruct [
    :project_path,
    :design_doc,
    :run_id,
    :dag,
    :current_node,
    :current_agent_id,
    :supervisor,
    :pubsub,
    :max_workers,
    status: :running,
    completed_nodes: []
  ]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  def get_state(pid) do
    GenServer.call(pid, :get_state)
  end

  def approve_checkpoint(pid) do
    GenServer.cast(pid, :approve_checkpoint)
  end

  def abort(pid) do
    GenServer.cast(pid, :abort)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_path = Keyword.fetch!(opts, :project_path)
    design_doc = Keyword.fetch!(opts, :design_doc)
    max_workers = Keyword.get(opts, :max_workers, 3)
    supervisor = Keyword.get(opts, :supervisor, SandboxSupervisor)
    pubsub = Keyword.get(opts, :pubsub)

    # Load DAG
    dag = DAG.load(project_path)

    # Create pipeline run record
    {:ok, run} = PipelineRuns.create(project_path, design_doc, max_workers: max_workers)

    # Find first node
    first_node = find_first_node(dag)

    state = %__MODULE__{
      project_path: project_path,
      design_doc: design_doc,
      run_id: run.id,
      dag: dag,
      current_node: first_node && first_node.id,
      supervisor: supervisor,
      pubsub: pubsub,
      max_workers: max_workers
    }

    # Update run with current node
    PipelineRuns.update(project_path, run.id, %{current_node: state.current_node})

    # Subscribe to sandbox events if pubsub configured
    if pubsub do
      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub, "sandbox:#{project_id}")
    end

    # Start first node (async to not block init)
    if first_node do
      send(self(), :start_current_node)
    end

    {:ok, state}
  end

  @impl true
  def handle_call(:get_state, _from, state) do
    public_state = %{
      run_id: state.run_id,
      design_doc: state.design_doc,
      current_node: state.current_node,
      completed_nodes: state.completed_nodes,
      status: state.status,
      max_workers: state.max_workers
    }
    {:reply, public_state, state}
  end

  @impl true
  def handle_cast(:approve_checkpoint, %{status: :paused} = state) do
    # Resume by starting next node
    send(self(), :advance_to_next_node)
    {:noreply, %{state | status: :running}}
  end

  def handle_cast(:approve_checkpoint, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast(:abort, state) do
    # Stop current agent if running
    if state.current_agent_id do
      SandboxSupervisor.stop_container(state.supervisor, state.current_agent_id)
    end

    PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
    broadcast_state_change(state, :aborted)

    {:stop, :normal, %{state | status: :failed}}
  end

  @impl true
  def handle_info(:start_current_node, state) do
    case start_node(state, state.current_node) do
      {:ok, agent_id} ->
        {:noreply, %{state | current_agent_id: agent_id}}

      {:error, reason} ->
        Logger.error("Failed to start node #{state.current_node}: #{inspect(reason)}")
        {:noreply, %{state | status: :failed}}
    end
  end

  @impl true
  def handle_info(:advance_to_next_node, state) do
    next_node = find_next_node(state.dag, state.current_node)

    if next_node do
      completed = [state.current_node | state.completed_nodes]
      state = %{state | current_node: next_node.id, completed_nodes: completed}

      PipelineRuns.update(state.project_path, state.run_id, %{
        current_node: next_node.id,
        completed_nodes: completed
      })

      send(self(), :start_current_node)
      {:noreply, state}
    else
      # Pipeline complete
      completed = [state.current_node | state.completed_nodes]
      PipelineRuns.update(state.project_path, state.run_id, %{
        status: :completed,
        current_node: nil,
        completed_nodes: completed
      })

      broadcast_state_change(state, :completed)
      {:noreply, %{state | status: :completed, current_node: nil, completed_nodes: completed}}
    end
  end

  @impl true
  def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}}, state)
      when agent_id == state.current_agent_id do
    # Agent completed successfully
    node = find_node(state.dag, state.current_node)
    edge = find_edge_from(state.dag, state.current_node)

    cond do
      # Check if this is a fan-out point
      edge && edge.fan_out ->
        handle_fan_out(state)

      # Check if checkpoint required
      requires_checkpoint?(state, node) ->
        PipelineRuns.update(state.project_path, state.run_id, %{status: :paused})
        broadcast_state_change(state, :awaiting_approval)
        {:noreply, %{state | status: :paused}}

      # Auto-advance
      true ->
        send(self(), :advance_to_next_node)
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}}, state)
      when agent_id == state.current_agent_id and subtype in ["error_max_turns", "error_during_execution"] do
    # Agent failed - check for failure prompt
    handle_agent_failure(state, subtype)
  end

  @impl true
  def handle_info({:sandbox_output, _agent_id, _output}, state) do
    # Ignore other sandbox output
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private functions

  defp find_first_node(%DAG{nodes: nodes, edges: edges}) do
    # First node has no incoming edges
    all_tos = MapSet.new(edges, & &1.to)
    Enum.find(nodes, fn n -> n.id not in all_tos end)
  end

  defp find_node(%DAG{nodes: nodes}, node_id) do
    Enum.find(nodes, &(&1.id == node_id))
  end

  defp find_edge_from(%DAG{edges: edges}, node_id) do
    Enum.find(edges, &(&1.from == node_id))
  end

  defp find_next_node(dag, current_id) do
    edge = find_edge_from(dag, current_id)
    if edge && edge.to, do: find_node(dag, edge.to), else: nil
  end

  defp start_node(state, node_id) do
    node = find_node(state.dag, node_id)

    prompt = build_node_prompt(state, node)

    case SandboxSupervisor.spawn_worker(
           state.supervisor,
           project_id: Path.basename(state.project_path),
           codebase_path: state.project_path,
           bead_id: "pipeline-#{state.run_id}-#{node_id}",
           bead_title: node.name,
           agent_config: node.agent_config,
           env: []
         ) do
      {:ok, container} ->
        broadcast_state_change(state, {:node_started, node_id})
        {:ok, container.id}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build_node_prompt(state, node) do
    base = "Execute this pipeline step: #{node.name}\n\nDesign doc: #{state.design_doc}"

    if node.prompt do
      "#{base}\n\nInstructions: #{node.prompt}"
    else
      base
    end
  end

  defp requires_checkpoint?(state, node) do
    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, config} -> config.requires_approval
      _ -> false
    end
  end

  defp handle_fan_out(state) do
    # TODO: Delegate to BeadsCoordinator, watch for fan-in
    Logger.info("Fan-out at #{state.current_node} - delegating to BeadsCoordinator")
    {:noreply, state}
  end

  defp handle_agent_failure(state, error_subtype) do
    node = find_node(state.dag, state.current_node)

    case AgentConfig.load(node.agent_config, state.project_path) do
      {:ok, %{on_failure_prompt: prompt}} when is_binary(prompt) ->
        # Spawn agent with failure prompt
        Logger.info("Agent failed, spawning with failure prompt")
        # TODO: Implement failure handling agent spawn
        {:noreply, %{state | status: :failed}}

      _ ->
        # No failure prompt, pause for user
        PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
        broadcast_state_change(state, {:node_failed, state.current_node, error_subtype})
        {:noreply, %{state | status: :failed}}
    end
  end

  defp broadcast_state_change(%{pubsub: nil}, _event), do: :ok

  defp broadcast_state_change(state, event) do
    project_id = Path.basename(state.project_path)
    Phoenix.PubSub.broadcast(state.pubsub, "pipeline:#{project_id}", {:pipeline_event, state.run_id, event})
  end
end
```

**Step 4: Run test to verify it passes**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace
```

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline_executor): add core pipeline orchestration GenServer"
```

---

## Task 4: Add Project Settings Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/project_settings.ex`
- Create: `apps/orchestrator/test/orchestrator/project_settings_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/project_settings_test.exs`:

```elixir
defmodule Orchestrator.ProjectSettingsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ProjectSettings

  @test_project System.tmp_dir!() |> Path.join("project_settings_test_#{:rand.uniform(10000)}")

  setup do
    File.mkdir_p!(Path.join(@test_project, ".i-love-you-3000"))
    on_exit(fn -> File.rm_rf!(@test_project) end)
    %{project_path: @test_project}
  end

  describe "load/1" do
    test "returns defaults when no settings file exists", %{project_path: project_path} do
      settings = ProjectSettings.load(project_path)

      assert settings.max_workers == 3
    end

    test "loads settings from file", %{project_path: project_path} do
      File.write!(
        Path.join([project_path, ".i-love-you-3000", "settings.json"]),
        ~s|{"max_workers": 5}|
      )

      settings = ProjectSettings.load(project_path)
      assert settings.max_workers == 5
    end
  end

  describe "save/2" do
    test "persists settings to file", %{project_path: project_path} do
      settings = %ProjectSettings{max_workers: 7}
      :ok = ProjectSettings.save(project_path, settings)

      loaded = ProjectSettings.load(project_path)
      assert loaded.max_workers == 7
    end
  end
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator/test/orchestrator/project_settings_test.exs --trace
```

Expected: FAIL - module ProjectSettings not found

**Step 3: Implement ProjectSettings**

Create `apps/orchestrator/lib/orchestrator/project_settings.ex`:

```elixir
defmodule Orchestrator.ProjectSettings do
  @moduledoc """
  Manages project-level settings in .i-love-you-3000/settings.json
  """

  @settings_file "settings.json"
  @default_max_workers 3

  defstruct max_workers: @default_max_workers

  @type t :: %__MODULE__{
          max_workers: non_neg_integer()
        }

  @doc """
  Loads project settings, returning defaults if file doesn't exist.
  """
  @spec load(String.t()) :: t()
  def load(project_path) do
    path = settings_path(project_path)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> from_map(data)
          _ -> %__MODULE__{}
        end

      {:error, _} ->
        %__MODULE__{}
    end
  end

  @doc """
  Saves project settings.
  """
  @spec save(String.t(), t()) :: :ok | {:error, term()}
  def save(project_path, %__MODULE__{} = settings) do
    path = settings_path(project_path)
    dir = Path.dirname(path)
    File.mkdir_p!(dir)

    content = Jason.encode!(to_map(settings), pretty: true)
    File.write(path, content)
  end

  defp settings_path(project_path) do
    Path.join([project_path, ".i-love-you-3000", @settings_file])
  end

  defp from_map(data) do
    %__MODULE__{
      max_workers: data["max_workers"] || @default_max_workers
    }
  end

  defp to_map(%__MODULE__{} = settings) do
    %{"max_workers" => settings.max_workers}
  end
end
```

**Step 4: Run test to verify it passes**

```bash
mix test apps/orchestrator/test/orchestrator/project_settings_test.exs --trace
```

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_settings.ex apps/orchestrator/test/orchestrator/project_settings_test.exs
git commit -m "feat(project_settings): add settings persistence for max_workers"
```

---

## Task 5: Add "Start Pipeline" UI - Modal Component

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs`:

```elixir
defmodule OrchestratorWebWeb.Components.PipelineStarterTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_starter_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    # Create project structure
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create design docs
    File.write!(Path.join(project_dir, "docs/plans/2026-01-19-feature-a-design.md"), "# Feature A")
    File.write!(Path.join(project_dir, "docs/plans/2026-01-19-feature-b-design.md"), "# Feature B")

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)
    :ok
  end

  test "shows available design docs when opened", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Click Start Pipeline button
    view |> element("button", "Start Pipeline") |> render_click()

    html = render(view)
    assert html =~ "Select Design Document"
    assert html =~ "feature-a-design.md"
    assert html =~ "feature-b-design.md"
  end

  test "shows max_workers input with default value", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")
    view |> element("button", "Start Pipeline") |> render_click()

    html = render(view)
    assert html =~ "Max Workers"
    assert html =~ ~s(value="3")
  end

  test "closes modal when Cancel clicked", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    view |> element("button", "Start Pipeline") |> render_click()
    assert render(view) =~ "Select Design Document"

    view |> element("button", "Cancel") |> render_click()
    refute render(view) =~ "Select Design Document"
  end
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs --trace
```

Expected: FAIL - "Start Pipeline" button not found

**Step 3: Add Start Pipeline button to dashboard**

In `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`, add button after "Edit Pipeline" (around line 84):

```elixir
<button
  phx-click="toggle_pipeline_starter"
  class="px-4 py-2 text-sm rounded-lg bg-green-600 hover:bg-green-700 text-white"
>
  Start Pipeline
</button>
```

Add assign in mount (around line 50):

```elixir
|> assign(:pipeline_starter_open, false)
```

Add event handler:

```elixir
@impl true
def handle_event("toggle_pipeline_starter", _params, socket) do
  {:noreply, assign(socket, :pipeline_starter_open, !socket.assigns.pipeline_starter_open)}
end
```

**Step 4: Create PipelineStarter component**

Create `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex`:

```elixir
defmodule OrchestratorWebWeb.Components.PipelineStarter do
  use OrchestratorWebWeb, :live_component

  alias Orchestrator.{PipelineRuns, ProjectSettings}

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:available_designs, [])
     |> assign(:selected_design, nil)
     |> assign(:max_workers, 3)}
  end

  @impl true
  def update(%{project_path: project_path} = assigns, socket) do
    designs = PipelineRuns.list_available_designs(project_path)
    settings = ProjectSettings.load(project_path)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:available_designs, designs)
     |> assign(:max_workers, settings.max_workers)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
      <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-lg p-6">
        <div class="flex justify-between items-center mb-4">
          <h2 class="text-xl font-semibold text-gray-100">Select Design Document</h2>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>

        <div class="space-y-4">
          <%= if @available_designs == [] do %>
            <p class="text-gray-400 italic">
              No design documents available. Create one using the brainstorming skill.
            </p>
          <% else %>
            <div class="space-y-2 max-h-64 overflow-y-auto">
              <%= for design <- @available_designs do %>
                <label class="flex items-center gap-3 p-3 rounded-lg bg-gray-700 hover:bg-gray-600 cursor-pointer">
                  <input
                    type="radio"
                    name="design"
                    value={design}
                    checked={@selected_design == design}
                    phx-click="select_design"
                    phx-value-design={design}
                    phx-target={@myself}
                    class="text-blue-500"
                  />
                  <span class="text-gray-100"><%= Path.basename(design) %></span>
                </label>
              <% end %>
            </div>

            <div class="pt-4 border-t border-gray-700">
              <label class="block text-sm font-medium text-gray-300 mb-2">Max Workers</label>
              <input
                type="number"
                min="1"
                max="10"
                value={@max_workers}
                phx-change="update_workers"
                phx-target={@myself}
                class="w-24 px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100"
              />
              <span class="ml-2 text-sm text-gray-400">parallel agents for fan-out</span>
            </div>
          <% end %>
        </div>

        <div class="flex justify-end gap-2 mt-6">
          <button
            phx-click="close"
            phx-target={@myself}
            class="px-4 py-2 rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Cancel
          </button>
          <button
            :if={@selected_design}
            phx-click="start_pipeline"
            phx-target={@myself}
            class="px-4 py-2 rounded-lg bg-green-600 hover:bg-green-700 text-white"
          >
            Start Pipeline
          </button>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("select_design", %{"design" => design}, socket) do
    {:noreply, assign(socket, :selected_design, design)}
  end

  @impl true
  def handle_event("update_workers", %{"value" => value}, socket) do
    workers = String.to_integer(value)
    {:noreply, assign(socket, :max_workers, workers)}
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_pipeline_starter)
    {:noreply, socket}
  end

  @impl true
  def handle_event("start_pipeline", _params, socket) do
    send(self(), {:start_pipeline, socket.assigns.selected_design, socket.assigns.max_workers})
    {:noreply, socket}
  end
end
```

**Step 5: Add component to dashboard render**

In dashboard_live.ex render function, add after DAG editor modal:

```elixir
<%!-- Pipeline Starter Modal --%>
<.live_component
  :if={@pipeline_starter_open}
  module={OrchestratorWebWeb.Components.PipelineStarter}
  id="pipeline-starter"
  project_path={@project_path}
/>
```

Add alias at top:

```elixir
alias OrchestratorWebWeb.Components.PipelineStarter
```

Add handlers:

```elixir
@impl true
def handle_info(:close_pipeline_starter, socket) do
  {:noreply, assign(socket, :pipeline_starter_open, false)}
end

@impl true
def handle_info({:start_pipeline, design_doc, max_workers}, socket) do
  # Start the pipeline executor
  case Orchestrator.PipelineExecutor.start_link(
         project_path: socket.assigns.project_path,
         design_doc: design_doc,
         max_workers: max_workers,
         supervisor: Orchestrator.SandboxSupervisor,
         pubsub: OrchestratorWeb.PubSub
       ) do
    {:ok, _pid} ->
      {:noreply,
       socket
       |> assign(:pipeline_starter_open, false)
       |> put_flash(:info, "Pipeline started: #{Path.basename(design_doc)}")}

    {:error, reason} ->
      {:noreply, put_flash(socket, :error, "Failed to start pipeline: #{inspect(reason)}")}
  end
end
```

**Step 6: Run test to verify it passes**

```bash
mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs --trace
```

Expected: PASS

**Step 7: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex \
        apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex \
        apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs
git commit -m "feat(ui): add Start Pipeline button and design doc selector modal"
```

---

## Task 6: Add Pipeline Progress Visualization

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Create PipelineProgress component**

Create `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`:

```elixir
defmodule OrchestratorWebWeb.Components.PipelineProgress do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWeb.DAG

  @impl true
  def mount(socket) do
    {:ok, assign(socket, :selected_node, nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, assign(socket, assigns)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="bg-gray-800 rounded-lg border border-gray-700 p-4">
      <div class="flex justify-between items-center mb-4">
        <h3 class="text-lg font-semibold text-gray-100">Pipeline Progress</h3>
        <div :if={@run} class="text-sm">
          <span class={"px-2 py-1 rounded #{status_color(@run.status)}"}>
            <%= status_label(@run.status) %>
          </span>
        </div>
      </div>

      <%= if @run do %>
        <div class="space-y-2">
          <%= for item <- @items do %>
            <%= if item.type == :node do %>
              <.node_box
                node={item.node}
                status={node_status(item.node.id, @run)}
                selected={@selected_node == item.node.id}
                myself={@myself}
              />
            <% else %>
              <.fan_marker type={item.type} />
            <% end %>
          <% end %>
        </div>

        <div :if={@run.status == :paused} class="mt-4 p-3 bg-yellow-900/50 rounded-lg border border-yellow-700">
          <p class="text-yellow-200 text-sm mb-2">Awaiting approval for: <%= @run.current_node %></p>
          <button
            phx-click="approve_checkpoint"
            phx-target={@myself}
            class="px-3 py-1 rounded bg-yellow-600 hover:bg-yellow-700 text-white text-sm"
          >
            Approve & Continue
          </button>
        </div>
      <% else %>
        <p class="text-gray-400 italic">No active pipeline</p>
      <% end %>
    </div>
    """
  end

  defp node_box(assigns) do
    ~H"""
    <div
      phx-click="select_node"
      phx-value-id={@node.id}
      phx-target={@myself}
      class={"flex items-center gap-3 p-3 rounded-lg cursor-pointer border-2 transition-all #{node_classes(@status, @selected)}"}
    >
      <div class={"w-3 h-3 rounded-full #{status_dot_color(@status)}"}></div>
      <div class="flex-1">
        <div class="font-medium text-gray-100"><%= @node.name %></div>
        <div class="text-sm text-gray-400"><%= @node.description %></div>
      </div>
      <div :if={@status == :running} class="text-blue-400">
        <span class="animate-pulse">●</span>
      </div>
    </div>
    """
  end

  defp fan_marker(assigns) do
    ~H"""
    <div class="flex items-center justify-center py-2">
      <div class={"px-3 py-1 rounded text-xs #{fan_classes(@type)}"}>
        <%= if @type == :fan_out, do: "◇ Fan Out", else: "◆ Fan In" %>
      </div>
    </div>
    """
  end

  defp node_status(node_id, run) do
    cond do
      node_id == run.current_node and run.status == :running -> :running
      node_id == run.current_node and run.status == :paused -> :awaiting_approval
      node_id in run.completed_nodes -> :completed
      true -> :pending
    end
  end

  defp node_classes(status, selected) do
    base = if selected, do: "border-blue-500", else: "border-transparent"

    case status do
      :running -> "#{base} bg-blue-900/30"
      :completed -> "#{base} bg-green-900/30"
      :awaiting_approval -> "#{base} bg-yellow-900/30 animate-pulse"
      :failed -> "#{base} bg-red-900/30"
      _ -> "#{base} bg-gray-700"
    end
  end

  defp status_dot_color(:running), do: "bg-blue-500 animate-pulse"
  defp status_dot_color(:completed), do: "bg-green-500"
  defp status_dot_color(:awaiting_approval), do: "bg-yellow-500"
  defp status_dot_color(:failed), do: "bg-red-500"
  defp status_dot_color(_), do: "bg-gray-500"

  defp status_color(:running), do: "bg-blue-600 text-blue-100"
  defp status_color(:paused), do: "bg-yellow-600 text-yellow-100"
  defp status_color(:completed), do: "bg-green-600 text-green-100"
  defp status_color(:failed), do: "bg-red-600 text-red-100"
  defp status_color(_), do: "bg-gray-600 text-gray-100"

  defp status_label(:running), do: "Running"
  defp status_label(:paused), do: "Awaiting Approval"
  defp status_label(:completed), do: "Completed"
  defp status_label(:failed), do: "Failed"
  defp status_label(_), do: "Unknown"

  defp fan_classes(:fan_out), do: "bg-purple-900 text-purple-200 border border-purple-700"
  defp fan_classes(:fan_in), do: "bg-indigo-900 text-indigo-200 border border-indigo-700"

  @impl true
  def handle_event("select_node", %{"id" => id}, socket) do
    {:noreply, assign(socket, :selected_node, id)}
  end

  @impl true
  def handle_event("approve_checkpoint", _params, socket) do
    send(self(), :approve_pipeline_checkpoint)
    {:noreply, socket}
  end
end
```

**Step 2: Update dashboard to show pipeline progress**

Add assigns for pipeline state in mount:

```elixir
|> assign(:pipeline_run, nil)
|> assign(:pipeline_executor, nil)
```

Subscribe to pipeline events in mount (inside connected? block):

```elixir
Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
```

Replace the DAG Progress panel in render:

```elixir
<%!-- Pipeline Progress --%>
<.live_component
  module={OrchestratorWebWeb.Components.PipelineProgress}
  id="pipeline-progress"
  run={@pipeline_run}
  items={DAG.list_items(DAG.load(@project_path))}
/>
```

Add handler for pipeline events:

```elixir
@impl true
def handle_info({:pipeline_event, run_id, event}, socket) do
  # Update pipeline run state
  case Orchestrator.PipelineRuns.get(socket.assigns.project_path, run_id) do
    {:ok, run} ->
      {:noreply, assign(socket, :pipeline_run, run)}

    _ ->
      {:noreply, socket}
  end
end

@impl true
def handle_info(:approve_pipeline_checkpoint, socket) do
  if socket.assigns.pipeline_executor do
    Orchestrator.PipelineExecutor.approve_checkpoint(socket.assigns.pipeline_executor)
  end
  {:noreply, socket}
end
```

Update start_pipeline handler to track executor pid:

```elixir
{:ok, pid} ->
  state = Orchestrator.PipelineExecutor.get_state(pid)
  {:ok, run} = Orchestrator.PipelineRuns.get(socket.assigns.project_path, state.run_id)

  {:noreply,
   socket
   |> assign(:pipeline_starter_open, false)
   |> assign(:pipeline_executor, pid)
   |> assign(:pipeline_run, run)
   |> put_flash(:info, "Pipeline started: #{Path.basename(design_doc)}")}
```

**Step 3: Run all tests**

```bash
mix test apps/orchestrator_web/test --trace
```

Expected: PASS

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex \
        apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(ui): add pipeline progress visualization with node status"
```

---

## Task 7: Update Seed Agent Configs with Pipeline Fields

**Files:**
- Modify: `apps/orchestrator_web/priv/seed_agents/*.json`

**Step 1: Update write-plan.json with requires_approval**

```json
{
  "name": "write-plan",
  "type": "worker",
  "skills": ["write-plan"],
  "requires_approval": true,
  "system_prompt": "You are an implementation planning agent. Read the design document and create a detailed, step-by-step implementation plan."
}
```

**Step 2: Update create-beads.json with requires_approval**

```json
{
  "name": "create-beads",
  "type": "worker",
  "skills": ["create-beads"],
  "requires_approval": true,
  "system_prompt": "You are a task breakdown agent. Read the implementation plan and create parallelizable bead units in .beads/issues.jsonl."
}
```

**Step 3: Update finish-dev.json with on_failure_prompt**

```json
{
  "name": "finish-dev",
  "type": "worker",
  "skills": ["finish-dev"],
  "on_failure_prompt": "The merge or completion step failed. Evaluate the error:\n- If it's a merge conflict, attempt to resolve it\n- If changes are incompatible with main, recommend restarting the bead\n- If it's a test failure, attempt to fix the failing tests\nRespond with {\"action\": \"retry|fixed|restart_bead|pause\", \"reason\": \"...\"}",
  "system_prompt": "You are a development completion agent. Finalize the work, ensure tests pass, and prepare for merge."
}
```

**Step 4: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/
git commit -m "feat(seed_agents): add requires_approval and on_failure_prompt to configs"
```

---

## Task 8: Add Settings UI for max_workers

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/settings/agents_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`

**Step 1: Create project settings route**

Add to router.ex:

```elixir
live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index
```

**Step 2: Create ProjectSettingsLive**

Create `apps/orchestrator_web/lib/orchestrator_web_web/live/settings/project_settings_live.ex`:

```elixir
defmodule OrchestratorWebWeb.Settings.ProjectSettingsLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.ProjectSettings

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    settings = ProjectSettings.load(project_path)

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:settings, settings)
     |> assign(:form, %{max_workers: settings.max_workers})}
  end

  defp get_project_path(project_name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{project_name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-gray-900 text-white p-8">
      <div class="max-w-2xl mx-auto">
        <div class="mb-4">
          <a href={"/projects/#{@project_name}"} class="text-gray-400 hover:text-white text-sm">
            ← Back to Dashboard
          </a>
        </div>

        <h1 class="text-2xl font-bold mb-8">Project Settings</h1>

        <.form for={@form} phx-submit="save" class="space-y-6">
          <div class="bg-gray-800 rounded-lg p-6">
            <h2 class="text-lg font-semibold mb-4">Pipeline Settings</h2>

            <div>
              <label class="block text-sm font-medium text-gray-300 mb-2">
                Max Workers
              </label>
              <input
                type="number"
                name="max_workers"
                min="1"
                max="10"
                value={@form[:max_workers]}
                class="w-32 px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100"
              />
              <p class="text-sm text-gray-400 mt-1">
                Maximum parallel agents during fan-out execution
              </p>
            </div>
          </div>

          <div class="flex gap-2">
            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
            >
              Save Settings
            </button>
          </div>
        </.form>

        <div class="mt-8 pt-8 border-t border-gray-700">
          <h2 class="text-lg font-semibold mb-4">Other Settings</h2>
          <a
            href={"/projects/#{@project_name}/settings/agents"}
            class="text-blue-400 hover:text-blue-300"
          >
            Agent Configurations →
          </a>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("save", %{"max_workers" => max_workers}, socket) do
    workers = String.to_integer(max_workers)
    settings = %ProjectSettings{max_workers: workers}

    case ProjectSettings.save(socket.assigns.project_path, settings) do
      :ok ->
        {:noreply,
         socket
         |> assign(:settings, settings)
         |> assign(:form, %{max_workers: workers})
         |> put_flash(:info, "Settings saved")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to save: #{inspect(reason)}")}
    end
  end
end
```

**Step 3: Update dashboard Settings link**

Change the Settings link in dashboard header to point to new settings page:

```elixir
<a
  href={"/projects/#{@project_name}/settings"}
  class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
>
  Settings
</a>
```

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/settings/project_settings_live.ex \
        apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex \
        apps/orchestrator_web/lib/orchestrator_web_web/router.ex
git commit -m "feat(ui): add project settings page with max_workers config"
```

---

## Summary

This implementation plan covers:

1. **AgentConfig extensions** - `requires_approval` and `on_failure_prompt` fields
2. **PipelineRuns module** - Persistence for pipeline run tracking
3. **PipelineExecutor GenServer** - Core orchestration logic
4. **ProjectSettings module** - Project-level configuration
5. **Start Pipeline UI** - Modal for selecting design docs
6. **Pipeline Progress UI** - Visual DAG with node status
7. **Seed config updates** - Checkpoints for write-plan and create-beads
8. **Settings UI** - Page to configure max_workers

**Not covered (future tasks):**
- Fan-out integration with BeadsCoordinator
- Fan-in completion detection
- Failure prompt agent spawning
- Node output side panel
- Pipeline header indicator
