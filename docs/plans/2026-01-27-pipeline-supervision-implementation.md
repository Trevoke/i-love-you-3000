# Pipeline Supervision Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Move PipelineExecutor under persistent supervision and make LiveView mounts async to fix pipeline crashes and Bandit timeouts.

**Architecture:** Add PipelineRegistry to application supervision tree, add PipelineSupervisor under each ProjectSupervisor, create Orchestrator.Pipelines facade module, refactor LiveViews to use async mount pattern.

**Tech Stack:** Elixir/OTP (GenServer, DynamicSupervisor, Registry), Phoenix LiveView

---

## Task 1: Add PipelineRegistry to Application Supervision Tree

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/application.ex`
- Test: `apps/orchestrator/test/orchestrator/pipelines_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/pipelines_test.exs`:

```elixir
defmodule Orchestrator.PipelinesTest do
  use ExUnit.Case, async: true

  describe "PipelineRegistry" do
    test "PipelineRegistry is started by application" do
      # Registry should be running
      assert Process.whereis(Orchestrator.PipelineRegistry) != nil
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs --seed 0`
Expected: FAIL with "Assertion with != failed" (registry doesn't exist)

**Step 3: Add PipelineRegistry to application.ex**

In `apps/orchestrator/lib/orchestrator/application.ex`, add the registry to children list:

```elixir
children = [
  {Registry, keys: :unique, name: Orchestrator.ProjectRegistry},
  {Registry, keys: :unique, name: Orchestrator.PipelineRegistry},
  {Orchestrator.SandboxSupervisor,
   name: Orchestrator.SandboxSupervisor, runner: runner, pubsub: pubsub},
  {DynamicSupervisor, name: Orchestrator.ProjectsSupervisor, strategy: :one_for_one}
]
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/application.ex apps/orchestrator/test/orchestrator/pipelines_test.exs
git commit -m "feat: add PipelineRegistry to application supervision tree"
```

---

## Task 2: Create PipelineSupervisor Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/pipeline_supervisor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_supervisor_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/pipeline_supervisor_test.exs`:

```elixir
defmodule Orchestrator.PipelineSupervisorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineSupervisor

  describe "start_link/1" do
    test "starts a DynamicSupervisor with given project_id" do
      {:ok, pid} = PipelineSupervisor.start_link(project_id: "test-project")
      assert Process.alive?(pid)

      # Should be a DynamicSupervisor
      assert %{active: 0} = DynamicSupervisor.count_children(pid)

      # Cleanup
      GenServer.stop(pid)
    end
  end

  describe "start_pipeline/2" do
    setup do
      {:ok, sup} = PipelineSupervisor.start_link(project_id: "test-project-#{System.unique_integer([:positive])}")
      on_exit(fn -> GenServer.stop(sup) end)
      %{supervisor: sup}
    end

    test "returns {:error, _} when project path doesn't exist", %{supervisor: sup} do
      result = PipelineSupervisor.start_pipeline(sup,
        project_path: "/nonexistent/path",
        design_doc: "test.md"
      )
      assert {:error, _} = result
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipeline_supervisor_test.exs --seed 0`
Expected: FAIL with "module Orchestrator.PipelineSupervisor is not available"

**Step 3: Create PipelineSupervisor module**

Create `apps/orchestrator/lib/orchestrator/pipeline_supervisor.ex`:

```elixir
defmodule Orchestrator.PipelineSupervisor do
  @moduledoc """
  DynamicSupervisor for PipelineExecutor processes within a project.

  Each project has its own PipelineSupervisor, allowing multiple pipelines
  to run concurrently for the same project.
  """

  use DynamicSupervisor

  def start_link(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    DynamicSupervisor.start_link(__MODULE__, opts, name: via_tuple(project_id))
  end

  defp via_tuple(project_id) do
    {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :pipeline_supervisor}}}
  end

  @impl true
  def init(_opts) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end

  @doc """
  Starts a new pipeline under this supervisor.

  Returns {:ok, run_id} on success, {:error, reason} on failure.
  """
  def start_pipeline(supervisor, opts) do
    child_spec = {Orchestrator.PipelineExecutor, opts}

    case DynamicSupervisor.start_child(supervisor, child_spec) do
      {:ok, pid} ->
        state = Orchestrator.PipelineExecutor.get_state(pid)
        {:ok, state.run_id}
      {:error, reason} ->
        {:error, reason}
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipeline_supervisor_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_supervisor.ex apps/orchestrator/test/orchestrator/pipeline_supervisor_test.exs
git commit -m "feat: create PipelineSupervisor DynamicSupervisor module"
```

---

## Task 3: Add PipelineSupervisor to ProjectSupervisor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_supervisor.ex`
- Test: `apps/orchestrator/test/orchestrator/project_supervisor_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator/test/orchestrator/project_supervisor_test.exs`:

```elixir
defmodule Orchestrator.ProjectSupervisorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ProjectSupervisor

  setup do
    project_id = "test-project-#{System.unique_integer([:positive])}"
    beads_dir = Path.join(System.tmp_dir!(), "beads_#{project_id}")
    File.mkdir_p!(beads_dir)

    on_exit(fn -> File.rm_rf!(beads_dir) end)

    %{project_id: project_id, beads_dir: beads_dir}
  end

  describe "init/1" do
    test "starts PipelineSupervisor as child", %{project_id: project_id, beads_dir: beads_dir} do
      {:ok, sup} = ProjectSupervisor.start_link(project_id: project_id, beads_dir: beads_dir)

      # PipelineSupervisor should be findable via Registry
      assert [{pid, _}] = Registry.lookup(
        Orchestrator.ProjectRegistry,
        {project_id, :pipeline_supervisor}
      )
      assert Process.alive?(pid)

      Supervisor.stop(sup)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/project_supervisor_test.exs --seed 0`
Expected: FAIL - PipelineSupervisor not found in registry

**Step 3: Add PipelineSupervisor to ProjectSupervisor init**

In `apps/orchestrator/lib/orchestrator/project_supervisor.ex`, update init/1:

```elixir
@impl true
def init(opts) do
  project_id = Keyword.fetch!(opts, :project_id)
  beads_dir = Keyword.fetch!(opts, :beads_dir)

  children = [
    {Orchestrator.BeadsWatcher,
     project_id: project_id,
     beads_dir: beads_dir,
     name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :beads_watcher}}}},
    {Orchestrator.PipelineSupervisor, project_id: project_id}
  ]

  Supervisor.init(children, strategy: :one_for_one)
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/project_supervisor_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_supervisor.ex apps/orchestrator/test/orchestrator/project_supervisor_test.exs
git commit -m "feat: add PipelineSupervisor as child of ProjectSupervisor"
```

---

## Task 4: Update PipelineExecutor to Register with PipelineRegistry

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipelines_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/pipelines_test.exs`:

```elixir
describe "PipelineExecutor registration" do
  setup do
    test_project = Path.join(System.tmp_dir!(), "pipeline_reg_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join([test_project, ".i-love-you-3000", "agents"]))
    File.mkdir_p!(Path.join(test_project, "docs/plans"))

    dag = %Orchestrator.DAG{
      nodes: [%Orchestrator.DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}],
      edges: [%Orchestrator.DAG.Edge{from: "step-1", to: nil}]
    }
    Orchestrator.DAG.save(test_project, dag)

    File.write!(
      Path.join([test_project, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    File.write!(Path.join(test_project, "docs/plans/test-design.md"), "# Test")

    on_exit(fn -> File.rm_rf!(test_project) end)

    %{project_path: test_project}
  end

  test "executor registers itself with PipelineRegistry on init", %{project_path: project_path} do
    {:ok, pid} = Orchestrator.PipelineExecutor.start_link(
      project_path: project_path,
      design_doc: "docs/plans/test-design.md",
      supervisor: nil,
      pubsub: nil
    )

    state = Orchestrator.PipelineExecutor.get_state(pid)
    run_id = state.run_id

    # Should be findable via Registry
    assert [{^pid, _}] = Registry.lookup(Orchestrator.PipelineRegistry, run_id)

    GenServer.stop(pid)

    # Should be removed from registry after stop
    assert [] = Registry.lookup(Orchestrator.PipelineRegistry, run_id)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs:"executor registers" --seed 0`
Expected: FAIL - registry lookup returns empty list

**Step 3: Update PipelineExecutor init to register**

In `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`, update init/1 (around line 258):

After creating the graph and before the final return, add:

```elixir
# Register with PipelineRegistry for lookup by run_id
Registry.register(Orchestrator.PipelineRegistry, graph.id, %{
  project_path: project_path,
  design_doc: design_doc
})
```

The updated init should have this section after `graph = ExecutionGraph.from_template(...)`:

```elixir
# Ensure runs directory exists and persist initial graph state
runs_dir = Path.join([project_path, ".i-love-you-3000", "runs"])
File.mkdir_p!(runs_dir)
:ok = GraphPersistence.save(project_path, graph)

# Register with PipelineRegistry for lookup by run_id
Registry.register(Orchestrator.PipelineRegistry, graph.id, %{
  project_path: project_path,
  design_doc: design_doc
})

# Ensure pipeline outputs directory exists
outputs_dir = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs"])
File.mkdir_p!(outputs_dir)
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipelines_test.exs
git commit -m "feat: register PipelineExecutor with PipelineRegistry on init"
```

---

## Task 5: Create Orchestrator.Pipelines Facade Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/pipelines.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipelines_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/pipelines_test.exs`:

```elixir
describe "Orchestrator.Pipelines API" do
  setup do
    test_project = Path.join(System.tmp_dir!(), "pipelines_api_test_#{System.unique_integer([:positive])}")
    project_id = Path.basename(test_project)
    beads_dir = Path.join(test_project, ".beads")

    File.mkdir_p!(Path.join([test_project, ".i-love-you-3000", "agents"]))
    File.mkdir_p!(Path.join(test_project, "docs/plans"))
    File.mkdir_p!(beads_dir)

    dag = %Orchestrator.DAG{
      nodes: [%Orchestrator.DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}],
      edges: [%Orchestrator.DAG.Edge{from: "step-1", to: nil}]
    }
    Orchestrator.DAG.save(test_project, dag)

    File.write!(
      Path.join([test_project, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    File.write!(Path.join(test_project, "docs/plans/test-design.md"), "# Test")

    # Start the project supervisor so PipelineSupervisor exists
    {:ok, _} = Orchestrator.ProjectSupervisor.start_link(project_id: project_id, beads_dir: beads_dir)

    on_exit(fn -> File.rm_rf!(test_project) end)

    %{project_path: test_project}
  end

  test "start/3 starts a pipeline and returns run_id", %{project_path: project_path} do
    assert {:ok, run_id} = Orchestrator.Pipelines.start(
      project_path,
      "docs/plans/test-design.md"
    )

    assert String.starts_with?(run_id, "run-")
  end

  test "find/1 returns pid for running pipeline", %{project_path: project_path} do
    {:ok, run_id} = Orchestrator.Pipelines.start(project_path, "docs/plans/test-design.md")

    assert {:ok, pid} = Orchestrator.Pipelines.find(run_id)
    assert Process.alive?(pid)
  end

  test "find/1 returns :not_running for unknown run_id" do
    assert :not_running = Orchestrator.Pipelines.find("run-nonexistent")
  end

  test "stop/1 stops a running pipeline", %{project_path: project_path} do
    {:ok, run_id} = Orchestrator.Pipelines.start(project_path, "docs/plans/test-design.md")
    {:ok, pid} = Orchestrator.Pipelines.find(run_id)

    assert :ok = Orchestrator.Pipelines.stop(run_id)

    # Give it a moment to stop
    Process.sleep(10)
    refute Process.alive?(pid)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs:"Orchestrator.Pipelines API" --seed 0`
Expected: FAIL with "module Orchestrator.Pipelines is not available"

**Step 3: Create the Pipelines facade module**

Create `apps/orchestrator/lib/orchestrator/pipelines.ex`:

```elixir
defmodule Orchestrator.Pipelines do
  @moduledoc """
  Public API for pipeline operations.

  This module provides a clean interface for starting, finding, and stopping
  pipelines without exposing the underlying supervision structure.
  """

  alias Orchestrator.{PipelineExecutor, PipelineSupervisor}

  @doc """
  Starts a new pipeline for the given project and design document.

  Returns {:ok, run_id} on success, {:error, reason} on failure.
  """
  @spec start(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def start(project_path, design_doc, opts \\ []) do
    project_id = Path.basename(project_path)

    case find_pipeline_supervisor(project_id) do
      {:ok, supervisor} ->
        pipeline_opts = Keyword.merge([
          project_path: project_path,
          design_doc: design_doc,
          supervisor: Orchestrator.SandboxSupervisor,
          pubsub: Application.get_env(:orchestrator, :pubsub)
        ], opts)

        PipelineSupervisor.start_pipeline(supervisor, pipeline_opts)

      :not_found ->
        {:error, :project_not_started}
    end
  end

  @doc """
  Finds a running pipeline by its run_id.

  Returns {:ok, pid} if running, :not_running if not found.
  """
  @spec find(String.t()) :: {:ok, pid()} | :not_running
  def find(run_id) do
    case Registry.lookup(Orchestrator.PipelineRegistry, run_id) do
      [{pid, _}] -> {:ok, pid}
      [] -> :not_running
    end
  end

  @doc """
  Lists all running pipelines for a project.

  Returns a list of maps with :run_id and :pid keys.
  """
  @spec list_running(String.t()) :: [%{run_id: String.t(), pid: pid()}]
  def list_running(project_path) do
    project_id = Path.basename(project_path)

    Registry.select(Orchestrator.PipelineRegistry, [
      {{:"$1", :"$2", %{project_path: project_path}}, [], [%{run_id: :"$1", pid: :"$2"}]}
    ])
  end

  @doc """
  Stops a running pipeline.

  Returns :ok if stopped, {:error, :not_running} if not found.
  """
  @spec stop(String.t()) :: :ok | {:error, :not_running}
  def stop(run_id) do
    case find(run_id) do
      {:ok, pid} ->
        PipelineExecutor.abort(pid)
        :ok
      :not_running ->
        {:error, :not_running}
    end
  end

  # Private functions

  defp find_pipeline_supervisor(project_id) do
    case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :pipeline_supervisor}) do
      [{pid, _}] -> {:ok, pid}
      [] -> :not_found
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipelines_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipelines.ex apps/orchestrator/test/orchestrator/pipelines_test.exs
git commit -m "feat: create Orchestrator.Pipelines facade module"
```

---

## Task 6: Refactor PipelineListLive to Use Async Mount

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`:

```elixir
describe "async mount" do
  test "mount returns immediately with loading state", %{conn: conn} do
    {:ok, view, html} = live(conn, "/projects/test-project")

    # Should show loading state initially (or data if already loaded)
    # The key test is that mount doesn't timeout
    assert html =~ "test-project" or html =~ "loading"
  end
end
```

**Step 2: Run test to verify current behavior**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs:"async mount" --seed 0`
Expected: May pass (mount works but is slow) - the real test is the refactor

**Step 3: Refactor mount to be async**

Replace the mount function in `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`:

```elixir
@impl true
def mount(%{"project_name" => project_name}, _session, socket) do
  project_path = get_project_path(project_name)

  # Subscribe to events immediately (before loading data)
  if connected?(socket) do
    Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
    # Trigger async data load
    send(self(), {:load_data, project_path})
  end

  {:ok,
   socket
   |> assign(:loading, true)
   |> assign(:project_name, project_name)
   |> assign(:project_path, project_path)
   |> assign(:design_docs, [])
   |> assign(:runs, [])
   |> assign(:expanded, MapSet.new())}
end

@impl true
def handle_info({:load_data, project_path}, socket) do
  # Verify project exists
  unless File.dir?(project_path) do
    {:noreply,
     socket
     |> put_flash(:error, "Project directory not found: #{project_path}")
     |> redirect(to: "/")}
  else
    # Add to recent projects
    OrchestratorWeb.RecentProjects.add(project_path)

    # Seed if needed
    unless OrchestratorWeb.Seeder.seeded?(project_path) do
      OrchestratorWeb.Seeder.seed(project_path)
    end

    # Load design docs and runs
    design_docs = GraphPersistence.list_available_designs(project_path)
    runs = GraphPersistence.list_runs(project_path)

    # Sort docs by activity and compute auto-expanded sections
    design_docs = sort_docs_by_activity(design_docs, runs)
    expanded = compute_auto_expanded(design_docs, runs)

    {:noreply,
     socket
     |> assign(:loading, false)
     |> assign(:design_docs, design_docs)
     |> assign(:runs, runs)
     |> assign(:expanded, expanded)}
  end
end
```

**Step 4: Update render to handle loading state**

Update the render function to show a loading indicator:

```elixir
@impl true
def render(assigns) do
  ~H"""
  <div class="min-h-screen flex flex-col">
    <%!-- Header --%>
    <header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
      <div class="flex items-center gap-4">
        <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
        <span class="text-gray-500">|</span>
        <span class="text-gray-100">{@project_name}</span>
      </div>
      <div class="flex items-center gap-4">
        <a
          href={"/projects/#{@project_name}/settings"}
          class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
        >
          Settings
        </a>
      </div>
    </header>

    <%!-- Loading state --%>
    <div :if={@loading} class="flex-1 flex items-center justify-center">
      <div class="animate-spin h-8 w-8 border-4 border-cyan-400 border-t-transparent rounded-full"></div>
    </div>

    <%!-- Main content --%>
    <main :if={!@loading} class="flex-1 p-6">
      <div class="max-w-4xl mx-auto">
        <h2 class="text-xl font-semibold text-gray-100 mb-4">Design Documents</h2>

        <div :if={@design_docs == []} class="text-gray-400 italic">
          No design documents found. Add files ending in <code>-design.md</code> to <code>docs/plans/</code>
        </div>

        <div class="space-y-2">
          <!-- rest of existing content unchanged -->
```

**Step 5: Run tests to verify**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs
git commit -m "refactor: make PipelineListLive mount async"
```

---

## Task 7: Update PipelineListLive to Use Pipelines API

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`

**Step 1: Update the start_run handler**

Replace the `handle_event("start_run", ...)` function:

```elixir
@impl true
def handle_event("start_run", %{"doc" => doc}, socket) do
  project_path = socket.assigns.project_path
  project_name = socket.assigns.project_name

  # Ensure project supervisor is started
  Orchestrator.start_project(project_path)

  case Orchestrator.Pipelines.start(project_path, doc) do
    {:ok, run_id} ->
      {:noreply, push_navigate(socket, to: "/projects/#{project_name}/runs/#{run_id}")}

    {:error, reason} ->
      {:noreply, put_flash(socket, :error, "Failed to start pipeline: #{inspect(reason)}")}
  end
end
```

**Step 2: Run existing tests**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex
git commit -m "refactor: use Orchestrator.Pipelines API in PipelineListLive"
```

---

## Task 8: Refactor PipelineDetailLive to Use Async Mount

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`

**Step 1: Refactor mount to be async**

Replace the mount function:

```elixir
@impl true
def mount(%{"project_name" => project_name, "run_id" => run_id}, _session, socket) do
  project_path = get_project_path(project_name)

  # Subscribe to events immediately
  if connected?(socket) do
    Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_name}")
    Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
    # Trigger async data load
    send(self(), {:load_data, project_path, run_id})
  end

  {:ok,
   socket
   |> assign(:loading, true)
   |> assign(:project_name, project_name)
   |> assign(:project_path, project_path)
   |> assign(:run_id, run_id)
   |> assign(:connection_status, :connecting)
   |> assign(:agents, [])
   |> assign(:activity, [])
   |> assign(:chat_open, false)
   |> assign(:dag_editor_open, false)
   |> assign(:pipeline_starter_open, false)
   |> assign(:lead_container_id, nil)
   |> assign(:lead_container, nil)
   |> assign(:chat_messages, [])
   |> assign(:graph, nil)
   |> assign(:pipeline_cost, 0.0)
   |> assign(:node_agents, %{})
   |> assign(:agent_panel_open, false)
   |> assign(:agent_panel_node, nil)
   |> assign(:agent_panel_container, nil)}
end
```

**Step 2: Add handle_info for data loading**

Add a new handle_info clause:

```elixir
@impl true
def handle_info({:load_data, project_path, run_id}, socket) do
  # Verify project exists
  unless File.dir?(project_path) do
    {:noreply,
     socket
     |> put_flash(:error, "Project directory not found: #{project_path}")
     |> redirect(to: "/")}
  else
    # Add to recent projects
    OrchestratorWeb.RecentProjects.add(project_path)

    # Seed if needed
    unless OrchestratorWeb.Seeder.seeded?(project_path) do
      OrchestratorWeb.Seeder.seed(project_path)
    end

    # Load persisted containers from store
    persisted_containers = Store.load_containers(project_path)

    # Find the most recent lead container
    lead_container =
      persisted_containers
      |> Enum.filter(&(&1.type == :lead))
      |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
      |> List.first()

    # Load the specific run
    case GraphPersistence.load(project_path, run_id) do
      {:ok, graph} ->
        {:noreply,
         socket
         |> assign(:loading, false)
         |> assign(:lead_container, lead_container)
         |> assign(:graph, graph)}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, "Pipeline run not found: #{run_id}")
         |> redirect(to: "/projects/#{socket.assigns.project_name}")}
    end
  end
end
```

**Step 3: Update render to handle loading state**

Add loading state to the render function (at the start of the template):

```elixir
<%!-- Loading state --%>
<div :if={@loading} class="min-h-screen flex items-center justify-center bg-gray-900">
  <div class="animate-spin h-8 w-8 border-4 border-cyan-400 border-t-transparent rounded-full"></div>
</div>

<div :if={!@loading} class="h-screen flex flex-col overflow-hidden">
  <%!-- rest of existing content wrapped in this div --%>
</div>
```

**Step 4: Run tests**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
git commit -m "refactor: make PipelineDetailLive mount async"
```

---

## Task 9: Update PipelineDetailLive to Use Pipelines API for Lookup

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`

**Step 1: Remove stored pipeline_executor PID usage**

Search for all uses of `socket.assigns.pipeline_executor` and replace with `Orchestrator.Pipelines.find(run_id)`:

In places where we call executor methods, change from:

```elixir
if socket.assigns.pipeline_executor do
  Orchestrator.PipelineExecutor.approve_checkpoint(socket.assigns.pipeline_executor)
end
```

To:

```elixir
case Orchestrator.Pipelines.find(socket.assigns.run_id) do
  {:ok, pid} -> Orchestrator.PipelineExecutor.approve_checkpoint(pid)
  :not_running -> :ok
end
```

**Step 2: Update stop_pipeline handler**

Replace the stop_pipeline implementation:

```elixir
def handle_info(:stop_pipeline, socket) do
  case Orchestrator.Pipelines.stop(socket.assigns.run_id) do
    :ok ->
      {:noreply, put_flash(socket, :info, "Pipeline stopped")}
    {:error, :not_running} ->
      {:noreply, put_flash(socket, :error, "Pipeline not running")}
  end
end
```

**Step 3: Remove pipeline_executor from assigns**

The `:pipeline_executor` assign is no longer needed. Remove it from mount and any places it's set.

**Step 4: Run tests**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
git commit -m "refactor: use Orchestrator.Pipelines API for executor lookup"
```

---

## Task 10: Integration Test - Pipeline Survives LiveView Death

**Files:**
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_survival_test.exs`

**Step 1: Write the integration test**

Create `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_survival_test.exs`:

```elixir
defmodule OrchestratorWebWeb.PipelineSurvivalTest do
  @moduledoc """
  Integration test verifying that pipelines survive LiveView disconnection.
  """
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("survival_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")
    project_id = "test-project"
    beads_dir = Path.join(project_dir, ".beads")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.mkdir_p!(beads_dir)

    # Create DAG
    dag = %Orchestrator.DAG{
      nodes: [%Orchestrator.DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}],
      edges: [%Orchestrator.DAG.Edge{from: "step-1", to: nil}]
    }
    Orchestrator.DAG.save(project_dir, dag)

    # Create agent config
    File.write!(
      Path.join([project_dir, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create design doc
    File.write!(Path.join(project_dir, "docs/plans/test-design.md"), "# Test Design")

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    # Start project supervisor
    {:ok, _} = Orchestrator.ProjectSupervisor.start_link(project_id: project_id, beads_dir: beads_dir)

    on_exit(fn ->
      File.rm_rf(test_base_dir)
    end)

    %{project_path: project_dir, project_id: project_id}
  end

  test "pipeline continues running after LiveView disconnects", %{conn: conn, project_path: project_path} do
    # Start a pipeline via the API
    {:ok, run_id} = Orchestrator.Pipelines.start(project_path, "docs/plans/test-design.md")

    # Verify pipeline is running
    assert {:ok, pid} = Orchestrator.Pipelines.find(run_id)
    assert Process.alive?(pid)

    # Open LiveView
    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run_id}")

    # Get the LiveView pid
    lv_pid = view.pid
    assert Process.alive?(lv_pid)

    # Kill the LiveView (simulating browser close)
    Process.exit(lv_pid, :kill)
    Process.sleep(50)

    # Verify LiveView is dead
    refute Process.alive?(lv_pid)

    # Verify pipeline is STILL running
    assert {:ok, ^pid} = Orchestrator.Pipelines.find(run_id)
    assert Process.alive?(pid)
  end
end
```

**Step 2: Run the integration test**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_survival_test.exs --seed 0`
Expected: PASS

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_survival_test.exs
git commit -m "test: add integration test for pipeline survival after LiveView death"
```

---

## Task 11: Run Full Test Suite and Fix Any Regressions

**Step 1: Run all tests**

```bash
mix test
```

**Step 2: Fix any failures**

If tests fail, investigate and fix. Common issues:
- Tests that directly call `PipelineExecutor.start_link` may need to be updated
- Tests that expect `pipeline_executor` in socket assigns need updating

**Step 3: Final commit**

```bash
git add -A
git commit -m "chore: fix test regressions from pipeline supervision refactor"
```

---

## Summary

| Task | Description |
|------|-------------|
| 1 | Add PipelineRegistry to application supervision tree |
| 2 | Create PipelineSupervisor module |
| 3 | Add PipelineSupervisor to ProjectSupervisor |
| 4 | Update PipelineExecutor to register with PipelineRegistry |
| 5 | Create Orchestrator.Pipelines facade module |
| 6 | Refactor PipelineListLive to use async mount |
| 7 | Update PipelineListLive to use Pipelines API |
| 8 | Refactor PipelineDetailLive to use async mount |
| 9 | Update PipelineDetailLive to use Pipelines API |
| 10 | Integration test - pipeline survives LiveView death |
| 11 | Run full test suite and fix regressions |
