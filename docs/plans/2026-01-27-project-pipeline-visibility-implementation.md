# Project Pipeline Visibility Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Replace single-pipeline dashboard with a list view showing all design docs and their pipeline runs.

**Architecture:** Split current `DashboardLive` into two views: `PipelineListLive` (project landing page with accordion of design docs/runs) and `PipelineDetailLive` (current detail view). Add `commit_sha` capture at pipeline start.

**Tech Stack:** Phoenix LiveView, Elixir, TailwindCSS

---

## Task 1: Add commit_sha to ExecutionGraph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Test: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/execution_graph_test.exs`:

```elixir
describe "commit_sha" do
  test "new/1 accepts commit_sha option" do
    graph = ExecutionGraph.new(commit_sha: "abc123def456")
    assert graph.commit_sha == "abc123def456"
  end

  test "from_template/2 accepts commit_sha option" do
    dag = %Orchestrator.DAG{nodes: [], edges: []}
    graph = ExecutionGraph.from_template(dag, commit_sha: "abc123def456")
    assert graph.commit_sha == "abc123def456"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph_test.exs --seed 0`
Expected: FAIL - `commit_sha` field doesn't exist

**Step 3: Add commit_sha field to ExecutionGraph struct**

In `apps/orchestrator/lib/orchestrator/execution_graph.ex`, update the defstruct around line 58:

```elixir
defstruct [
  :id,
  :template_source,
  :commit_sha,        # NEW: HEAD SHA at pipeline start
  nodes: %{},
  edges: [],
  root_node: nil
]

@type t :: %__MODULE__{
        id: String.t(),
        template_source: String.t() | nil,
        commit_sha: String.t() | nil,
        nodes: %{String.t() => Node.t()},
        edges: [Edge.t()],
        root_node: String.t() | nil
      }
```

Update `new/1` around line 78:

```elixir
def new(opts \\ []) do
  %__MODULE__{
    id: generate_id(),
    template_source: Keyword.get(opts, :template_source),
    commit_sha: Keyword.get(opts, :commit_sha),
    nodes: %{},
    edges: [],
    root_node: nil
  }
end
```

Update `from_template/2` around line 99 to pass commit_sha through:

```elixir
def from_template(%DAG{nodes: dag_nodes, edges: dag_edges}, opts \\ []) do
  # ... existing code ...

  %__MODULE__{
    id: generate_id(),
    template_source: Keyword.get(opts, :template_source),
    commit_sha: Keyword.get(opts, :commit_sha),
    nodes: nodes,
    edges: edges,
    root_node: root
  }
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat: add commit_sha field to ExecutionGraph"
```

---

## Task 2: Persist and load commit_sha

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Test: `apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs`

**Step 1: Write the failing test**

Add to persistence test file:

```elixir
describe "commit_sha persistence" do
  test "save and load preserves commit_sha", %{project_path: project_path} do
    graph = %ExecutionGraph{
      id: "run-commitsha1234567",
      template_source: "docs/plans/test-design.md",
      commit_sha: "abc123def456789",
      nodes: %{},
      edges: [],
      root_node: nil
    }

    :ok = Persistence.save(project_path, graph)
    {:ok, loaded} = Persistence.load(project_path, graph.id)

    assert loaded.commit_sha == "abc123def456789"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph/persistence_test.exs --seed 0`
Expected: FAIL - commit_sha not persisted/loaded

**Step 3: Update persistence to include commit_sha**

In `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`:

Update `to_map/1` around line 50:

```elixir
defp to_map(%ExecutionGraph{} = graph) do
  %{
    "id" => graph.id,
    "template_source" => graph.template_source,
    "commit_sha" => graph.commit_sha,
    "root_node" => graph.root_node,
    "nodes" => graph.nodes |> Enum.map(fn {_id, node} -> node_to_map(node) end),
    "edges" => Enum.map(graph.edges, &edge_to_map/1)
  }
end
```

Update `from_map/1` around line 82:

```elixir
defp from_map(data) do
  nodes =
    data["nodes"]
    |> Enum.map(&node_from_map/1)
    |> Map.new(fn node -> {node.id, node} end)

  edges = Enum.map(data["edges"], &edge_from_map/1)

  %ExecutionGraph{
    id: data["id"],
    template_source: data["template_source"],
    commit_sha: data["commit_sha"],
    root_node: data["root_node"],
    nodes: nodes,
    edges: edges
  }
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph/persistence_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
git commit -m "feat: persist commit_sha in graph.json"
```

---

## Task 3: Capture commit_sha at pipeline start

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to pipeline_executor_test.exs:

```elixir
describe "commit_sha capture" do
  test "captures HEAD SHA when starting pipeline", %{project_path: project_path} do
    # Initialize a git repo in the test project
    System.cmd("git", ["init"], cd: project_path)
    System.cmd("git", ["config", "user.email", "test@test.com"], cd: project_path)
    System.cmd("git", ["config", "user.name", "Test"], cd: project_path)
    File.write!(Path.join(project_path, "test.txt"), "test")
    System.cmd("git", ["add", "."], cd: project_path)
    System.cmd("git", ["commit", "-m", "initial"], cd: project_path)

    # Get the actual HEAD SHA
    {expected_sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: project_path)
    expected_sha = String.trim(expected_sha)

    {:ok, pid} = PipelineExecutor.start_link(
      project_path: project_path,
      design_doc: "docs/plans/test-design.md",
      supervisor: nil,
      pubsub: nil
    )

    state = PipelineExecutor.get_state(pid)

    assert state.graph.commit_sha == expected_sha
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipeline_executor_test.exs:"commit_sha capture" --seed 0`
Expected: FAIL - commit_sha is nil

**Step 3: Capture commit_sha in init**

In `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`, update init around line 258:

```elixir
def init(opts) do
  project_path = Keyword.fetch!(opts, :project_path)
  design_doc = Keyword.fetch!(opts, :design_doc)
  max_workers = Keyword.get(opts, :max_workers, 3)
  supervisor = Keyword.get(opts, :supervisor, SandboxSupervisor)
  pubsub = Keyword.get(opts, :pubsub)

  # Capture current HEAD SHA
  commit_sha = get_head_sha(project_path)

  # Load DAG template and create ExecutionGraph
  dag = Orchestrator.DAG.load(project_path)
  graph = ExecutionGraph.from_template(dag,
    template_source: design_doc,
    commit_sha: commit_sha
  )

  # ... rest of init unchanged ...
end

defp get_head_sha(project_path) do
  case System.cmd("git", ["rev-parse", "HEAD"], cd: project_path, stderr_to_stdout: true) do
    {sha, 0} -> String.trim(sha)
    _ -> nil
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/pipeline_executor_test.exs:"commit_sha capture" --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: capture HEAD SHA at pipeline start"
```

---

## Task 4: Add started_at to ExecutionGraph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Test: existing tests should be updated

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/execution_graph_test.exs`:

```elixir
test "new/1 sets started_at to current time" do
  before = DateTime.utc_now()
  graph = ExecutionGraph.new()
  after_time = DateTime.utc_now()

  assert graph.started_at != nil
  assert DateTime.compare(graph.started_at, before) in [:gt, :eq]
  assert DateTime.compare(graph.started_at, after_time) in [:lt, :eq]
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph_test.exs:"sets started_at" --seed 0`
Expected: FAIL - started_at field doesn't exist

**Step 3: Add started_at field**

In `apps/orchestrator/lib/orchestrator/execution_graph.ex`, update struct:

```elixir
defstruct [
  :id,
  :template_source,
  :commit_sha,
  :started_at,          # NEW: when pipeline was created
  nodes: %{},
  edges: [],
  root_node: nil
]
```

Update `new/1`:

```elixir
def new(opts \\ []) do
  %__MODULE__{
    id: generate_id(),
    template_source: Keyword.get(opts, :template_source),
    commit_sha: Keyword.get(opts, :commit_sha),
    started_at: DateTime.utc_now(),
    nodes: %{},
    edges: [],
    root_node: nil
  }
end
```

Update `from_template/2` similarly to set `started_at: DateTime.utc_now()`.

In `persistence.ex`, update `to_map/1`:

```elixir
"started_at" => if(graph.started_at, do: DateTime.to_iso8601(graph.started_at)),
```

Update `from_map/1`:

```elixir
started_at: parse_datetime(data["started_at"]),
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/execution_graph_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat: add started_at timestamp to ExecutionGraph"
```

---

## Task 5: Create PipelineListLive skeleton

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`

**Step 1: Write the failing test**

Create `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`:

```elixir
defmodule OrchestratorWebWeb.PipelineListLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_list_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  describe "mount" do
    test "renders pipeline list with project name", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/projects/test-project")
      assert html =~ "test-project"
      assert html =~ "Design Documents"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: FAIL - route still points to DashboardLive

**Step 3: Create PipelineListLive and update router**

Create `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`:

```elixir
defmodule OrchestratorWebWeb.PipelineListLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)

    unless File.dir?(project_path) do
      {:ok,
       socket
       |> put_flash(:error, "Project directory not found: #{project_path}")
       |> redirect(to: "/")}
    else
      OrchestratorWeb.RecentProjects.add(project_path)

      unless OrchestratorWeb.Seeder.seeded?(project_path) do
        OrchestratorWeb.Seeder.seed(project_path)
      end

      if connected?(socket) do
        Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
      end

      design_docs = GraphPersistence.list_available_designs(project_path)
      runs = GraphPersistence.list_runs(project_path)

      {:ok,
       socket
       |> assign(:project_name, project_name)
       |> assign(:project_path, project_path)
       |> assign(:design_docs, design_docs)
       |> assign(:runs, runs)
       |> assign(:expanded, MapSet.new())}
    end
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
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

      <main class="flex-1 p-6">
        <h2 class="text-xl font-semibold text-gray-100 mb-4">Design Documents</h2>

        <div class="space-y-2">
          <%= for doc <- @design_docs do %>
            <.design_doc_section
              doc={doc}
              runs={runs_for_doc(@runs, doc)}
              expanded={MapSet.member?(@expanded, doc)}
              project_name={@project_name}
            />
          <% end %>

          <div :if={@design_docs == []} class="text-gray-400 italic">
            No design documents found in docs/plans/
          </div>
        </div>
      </main>
    </div>
    """
  end

  defp design_doc_section(assigns) do
    ~H"""
    <div class="bg-gray-800 rounded-lg border border-gray-700">
      <div
        class="flex items-center justify-between px-4 py-3 cursor-pointer hover:bg-gray-700/50"
        phx-click="toggle_section"
        phx-value-doc={@doc}
      >
        <div class="flex items-center gap-2">
          <span class="text-gray-400">{if @expanded, do: "▼", else: "▶"}</span>
          <span class="text-gray-100">{Path.basename(@doc)}</span>
          <span class="text-gray-500 text-sm">({length(@runs)} runs)</span>
        </div>
        <button
          phx-click="start_run"
          phx-value-doc={@doc}
          class="px-3 py-1 text-sm rounded bg-green-600 hover:bg-green-700 text-white"
        >
          Run ▶
        </button>
      </div>

      <div :if={@expanded} class="border-t border-gray-700 px-4 py-2 space-y-1">
        <%= for run <- @runs do %>
          <.run_row run={run} project_name={@project_name} />
        <% end %>

        <div :if={@runs == []} class="text-gray-500 text-sm italic py-2">
          No runs yet
        </div>
      </div>
    </div>
    """
  end

  defp run_row(assigns) do
    ~H"""
    <a
      href={"/projects/#{@project_name}/runs/#{@run.id}"}
      class="flex items-center gap-4 px-2 py-2 rounded hover:bg-gray-700/50"
    >
      <span class={"w-2 h-2 rounded-full #{status_color(@run)}"}></span>
      <span class="text-gray-300 font-mono text-sm">{short_id(@run.id)}</span>
      <span class="text-gray-500 font-mono text-sm">{short_sha(@run.commit_sha)}</span>
      <span class="text-gray-500 text-sm">{relative_time(@run.started_at)}</span>
      <span class={"text-sm #{status_text_color(@run)}"}>{progress_text(@run)}</span>
    </a>
    """
  end

  defp runs_for_doc(runs, doc) do
    runs
    |> Enum.filter(&(&1.template_source == doc))
    |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
  end

  defp short_id("run-" <> rest), do: "run-#{String.slice(rest, 0, 8)}"
  defp short_id(id), do: id

  defp short_sha(nil), do: "-------"
  defp short_sha(sha), do: String.slice(sha, 0, 7)

  defp relative_time(nil), do: ""
  defp relative_time(dt) do
    diff = DateTime.diff(DateTime.utc_now(), dt, :second)
    cond do
      diff < 60 -> "#{diff}s ago"
      diff < 3600 -> "#{div(diff, 60)}m ago"
      diff < 86400 -> "#{div(diff, 3600)}h ago"
      true -> "#{div(diff, 86400)}d ago"
    end
  end

  defp status_color(run) do
    case Orchestrator.ExecutionGraph.status(run) do
      :running -> "bg-blue-500 animate-pulse"
      :completed -> "bg-green-500"
      :failed -> "bg-red-500"
      _ -> "bg-gray-500"
    end
  end

  defp status_text_color(run) do
    case Orchestrator.ExecutionGraph.status(run) do
      :running -> "text-blue-400"
      :completed -> "text-green-400"
      :failed -> "text-red-400"
      _ -> "text-gray-400"
    end
  end

  defp progress_text(run) do
    nodes = Map.values(run.nodes)
    total = length(nodes)
    completed = Enum.count(nodes, &(&1.status == :completed))

    case Orchestrator.ExecutionGraph.status(run) do
      :running -> "Running #{completed}/#{total}"
      :completed -> "Done #{total}/#{total}"
      :failed -> "Failed #{completed}/#{total}"
      _ -> "Pending #{completed}/#{total}"
    end
  end

  @impl true
  def handle_event("toggle_section", %{"doc" => doc}, socket) do
    expanded = socket.assigns.expanded

    new_expanded =
      if MapSet.member?(expanded, doc) do
        MapSet.delete(expanded, doc)
      else
        MapSet.put(expanded, doc)
      end

    {:noreply, assign(socket, :expanded, new_expanded)}
  end

  @impl true
  def handle_event("start_run", %{"doc" => doc}, socket) do
    # Will be implemented to start pipeline and redirect to detail view
    {:noreply, push_navigate(socket, to: "/projects/#{socket.assigns.project_name}/runs/new?doc=#{URI.encode(doc)}")}
  end

  @impl true
  def handle_info({:pipeline_event, run_id, _event}, socket) do
    # Reload runs to reflect status changes
    runs = GraphPersistence.list_runs(socket.assigns.project_path)
    {:noreply, assign(socket, :runs, runs)}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}
end
```

Update `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`:

```elixir
scope "/", OrchestratorWebWeb do
  pipe_through :browser

  live "/", ProjectPickerLive, :index
  live "/projects/:project_name", PipelineListLive, :index
  live "/projects/:project_name/runs/:run_id", PipelineDetailLive, :index
  live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index
  live "/projects/:project_name/settings/agents", Settings.AgentsLive, :index
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/lib/orchestrator_web_web/router.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs
git commit -m "feat: create PipelineListLive skeleton"
```

---

## Task 6: Rename DashboardLive to PipelineDetailLive

**Files:**
- Rename: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex` → `pipeline_detail_live.ex`
- Rename: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs` → `pipeline_detail_live_test.exs`
- Modify: Module name and mount params

**Step 1: Write the failing test**

Update test file to new name and route:

```elixir
defmodule OrchestratorWebWeb.PipelineDetailLiveTest do
  # ... same setup ...

  describe "mount" do
    test "renders detail view with run info", %{conn: conn, project_path: project_path} do
      # Create a graph first
      graph = %ExecutionGraph{
        id: "run-detailtest12345",
        template_source: "docs/plans/test-design.md",
        nodes: %{},
        edges: [],
        root_node: nil
      }
      :ok = GraphPersistence.save(project_path, graph)

      {:ok, _view, html} = live(conn, "/projects/test-project/runs/run-detailtest12345")
      assert html =~ "test-project"
      assert html =~ "Pipeline Progress"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs --seed 0`
Expected: FAIL - route/module doesn't exist

**Step 3: Rename and update module**

Rename file:
```bash
mv apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
mv apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs
```

Update module name in `pipeline_detail_live.ex`:

```elixir
defmodule OrchestratorWebWeb.PipelineDetailLive do
```

Update mount to accept run_id:

```elixir
@impl true
def mount(%{"project_name" => project_name, "run_id" => run_id}, _session, socket) do
  project_path = get_project_path(project_name)

  # ... existing validation ...

  # Load the specific run
  case GraphPersistence.load(project_path, run_id) do
    {:ok, graph} ->
      {:ok,
       socket
       |> assign(:project_name, project_name)
       |> assign(:project_path, project_path)
       |> assign(:run_id, run_id)
       |> assign(:graph, graph)
       # ... rest of assigns ...
      }

    {:error, _} ->
      {:ok,
       socket
       |> put_flash(:error, "Pipeline run not found: #{run_id}")
       |> redirect(to: "/projects/#{project_name}")}
  end
end
```

Add back link in render:

```elixir
<header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
  <div class="flex items-center gap-4">
    <a href={"/projects/#{@project_name}"} class="text-gray-400 hover:text-gray-200">
      ← Back to pipelines
    </a>
    <span class="text-gray-500">|</span>
    <span class="text-gray-100">{short_id(@run_id)}</span>
    <span class="text-gray-500">|</span>
    <span class="text-gray-400">{Path.basename(@graph.template_source || "")}</span>
    <span :if={@graph.commit_sha} class="text-gray-500 font-mono text-sm">
      {String.slice(@graph.commit_sha, 0, 7)}
    </span>
  </div>
  <!-- ... rest of header ... -->
</header>
```

Update test module name.

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "refactor: rename DashboardLive to PipelineDetailLive"
```

---

## Task 7: Auto-expand sections with running/recent pipelines

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`

**Step 1: Write the failing test**

Add to pipeline_list_live_test.exs:

```elixir
describe "auto-expansion" do
  test "auto-expands sections with running pipelines", %{conn: conn, project_path: project_path} do
    # Create design doc
    File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

    # Create a running pipeline
    node = %ExecutionGraph.Node{
      id: "exec-autoexpand",
      node_type: "write-plan",
      status: :running,
      container_id: "agent-test"
    }
    graph = %ExecutionGraph{
      id: "run-autoexpand12345",
      template_source: "docs/plans/test-design.md",
      started_at: DateTime.utc_now(),
      nodes: %{node.id => node},
      edges: [],
      root_node: node.id
    }
    :ok = GraphPersistence.save(project_path, graph)

    {:ok, _view, html} = live(conn, "/projects/test-project")

    # Section should be expanded (shows run details)
    assert html =~ "run-autoexpa"  # short id
    assert html =~ "Running"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs:"auto-expands" --seed 0`
Expected: FAIL - section collapsed by default

**Step 3: Implement auto-expansion logic**

In `pipeline_list_live.ex`, update mount:

```elixir
def mount(%{"project_name" => project_name}, _session, socket) do
  # ... existing code ...

  design_docs = GraphPersistence.list_available_designs(project_path)
  runs = GraphPersistence.list_runs(project_path)

  # Auto-expand sections with running or recent (24h) runs
  expanded = compute_auto_expanded(design_docs, runs)

  {:ok,
   socket
   |> assign(:project_name, project_name)
   |> assign(:project_path, project_path)
   |> assign(:design_docs, sort_docs_by_activity(design_docs, runs))
   |> assign(:runs, runs)
   |> assign(:expanded, expanded)}
end

defp compute_auto_expanded(docs, runs) do
  now = DateTime.utc_now()
  twenty_four_hours_ago = DateTime.add(now, -86400, :second)

  docs
  |> Enum.filter(fn doc ->
    doc_runs = Enum.filter(runs, &(&1.template_source == doc))

    Enum.any?(doc_runs, fn run ->
      # Running pipeline
      Orchestrator.ExecutionGraph.status(run) == :running ||
      # Recent pipeline (started within 24h)
      (run.started_at && DateTime.compare(run.started_at, twenty_four_hours_ago) == :gt)
    end)
  end)
  |> MapSet.new()
end

defp sort_docs_by_activity(docs, runs) do
  Enum.sort_by(docs, fn doc ->
    doc_runs = Enum.filter(runs, &(&1.template_source == doc))

    has_running = Enum.any?(doc_runs, &(Orchestrator.ExecutionGraph.status(&1) == :running))

    latest_start = doc_runs
                   |> Enum.map(& &1.started_at)
                   |> Enum.reject(&is_nil/1)
                   |> Enum.max(DateTime, fn -> ~U[1970-01-01 00:00:00Z] end)

    # Sort: running first (0), then by recency (negative timestamp for desc)
    {if(has_running, do: 0, else: 1), DateTime.to_unix(latest_start) * -1}
  end)
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs
git commit -m "feat: auto-expand sections with running/recent pipelines"
```

---

## Task 8: Implement "Start Run" button

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`

**Step 1: Write the failing test**

Add to pipeline_list_live_test.exs:

```elixir
describe "start run" do
  test "clicking Run button starts pipeline and redirects to detail", %{conn: conn, project_path: project_path} do
    # Create design doc and dag.json
    File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

    dag_content = Jason.encode!(%{
      "nodes" => [%{"id" => "write-plan", "agent_config" => "write-plan"}],
      "edges" => []
    })
    File.write!(Path.join(project_path, ".i-love-you-3000/dag.json"), dag_content)

    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Click Run button (need to expand section first)
    view |> element("button", "Run ▶") |> render_click()

    # Should redirect to detail view
    # The redirect path contains a run ID
    assert_redirect(view, ~r"/projects/test-project/runs/run-")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs:"clicking Run button" --seed 0`
Expected: FAIL - no redirect happens

**Step 3: Implement start_run handler**

Update `handle_event("start_run", ...)` in pipeline_list_live.ex:

```elixir
@impl true
def handle_event("start_run", %{"doc" => doc}, socket) do
  project_path = socket.assigns.project_path
  project_name = socket.assigns.project_name

  case Orchestrator.PipelineExecutor.start_link(
         project_path: project_path,
         design_doc: doc,
         max_workers: 3,
         supervisor: Orchestrator.SandboxSupervisor,
         pubsub: OrchestratorWeb.PubSub
       ) do
    {:ok, pid} ->
      state = Orchestrator.PipelineExecutor.get_state(pid)
      run_id = state.graph.id

      {:noreply, push_navigate(socket, to: "/projects/#{project_name}/runs/#{run_id}")}

    {:error, reason} ->
      {:noreply, put_flash(socket, :error, "Failed to start pipeline: #{inspect(reason)}")}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs
git commit -m "feat: implement Start Run button"
```

---

## Task 9: Real-time updates in list view

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs`

**Step 1: Write the failing test**

Add to pipeline_list_live_test.exs:

```elixir
describe "real-time updates" do
  test "updates status when pipeline event received", %{conn: conn, project_path: project_path} do
    # Create design doc
    File.write!(Path.join(project_path, "docs/plans/test-design.md"), "# Test")

    # Create a pending pipeline
    node = %ExecutionGraph.Node{
      id: "exec-realtime",
      node_type: "write-plan",
      status: :pending
    }
    graph = %ExecutionGraph{
      id: "run-realtime123456",
      template_source: "docs/plans/test-design.md",
      started_at: DateTime.utc_now(),
      nodes: %{node.id => node},
      edges: [],
      root_node: node.id
    }
    :ok = GraphPersistence.save(project_path, graph)

    {:ok, view, html} = live(conn, "/projects/test-project")

    # Initially shows pending
    assert html =~ "Pending"

    # Update graph to running
    updated_node = %{node | status: :running, container_id: "agent-test"}
    updated_graph = %{graph | nodes: %{node.id => updated_node}}
    :ok = GraphPersistence.save(project_path, updated_graph)

    # Simulate pipeline event
    send(view.pid, {:pipeline_event, graph.id, :node_started})

    # Should now show running
    html = render(view)
    assert html =~ "Running"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs:"updates status" --seed 0`
Expected: FAIL - status not updated

**Step 3: The handle_info is already implemented**

The `handle_info({:pipeline_event, ...})` already reloads runs. Verify it's correct:

```elixir
@impl true
def handle_info({:pipeline_event, _run_id, _event}, socket) do
  runs = GraphPersistence.list_runs(socket.assigns.project_path)
  {:noreply, assign(socket, :runs, runs)}
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_list_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs
git commit -m "feat: real-time status updates in pipeline list"
```

---

## Task 10: Update PipelineDetailLive to work without executor PID

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs`

**Step 1: Write the failing test**

Add to pipeline_detail_live_test.exs:

```elixir
describe "loading persisted run" do
  test "loads and displays a completed run from disk", %{conn: conn, project_path: project_path} do
    # Create a completed graph (no executor running)
    node = %ExecutionGraph.Node{
      id: "exec-completed",
      node_type: "write-plan",
      status: :completed,
      completed_at: DateTime.utc_now()
    }
    graph = %ExecutionGraph{
      id: "run-completed12345",
      template_source: "docs/plans/test-design.md",
      commit_sha: "abc123def",
      started_at: DateTime.add(DateTime.utc_now(), -3600),
      nodes: %{node.id => node},
      edges: [],
      root_node: node.id
    }
    :ok = GraphPersistence.save(project_path, graph)

    {:ok, _view, html} = live(conn, "/projects/test-project/runs/run-completed12345")

    assert html =~ "write-plan"
    assert html =~ "abc123d"  # short SHA
    assert html =~ "Back to pipelines"
  end
end
```

**Step 2: Run test to verify it passes**

The implementation from Task 6 should already handle this. Run:

`cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs:"loads and displays" --seed 0`
Expected: PASS (if Task 6 was implemented correctly)

**Step 3: If needed, fix the mount to not require executor**

Ensure mount doesn't fail when there's no running executor:

```elixir
@impl true
def mount(%{"project_name" => project_name, "run_id" => run_id}, _session, socket) do
  # ... load graph ...

  {:ok,
   socket
   |> assign(:pipeline_executor, nil)  # May be nil for completed runs
   # ... other assigns ...
  }
end
```

**Step 4: Run full test suite**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_detail_live_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs
git commit -m "fix: PipelineDetailLive works without running executor"
```

---

## Task 11: Final integration test

**Files:**
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_visibility_integration_test.exs`

**Step 1: Write the integration test**

Create `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_visibility_integration_test.exs`:

```elixir
defmodule OrchestratorWebWeb.PipelineVisibilityIntegrationTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("visibility_int_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    # Create design docs
    File.write!(Path.join(project_dir, "docs/plans/feature-a-design.md"), "# Feature A")
    File.write!(Path.join(project_dir, "docs/plans/feature-b-design.md"), "# Feature B")

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  test "full workflow: list → detail → back", %{conn: conn, project_path: project_path} do
    # Create some runs
    run1 = create_run(project_path, "docs/plans/feature-a-design.md", :completed)
    run2 = create_run(project_path, "docs/plans/feature-a-design.md", :running)
    _run3 = create_run(project_path, "docs/plans/feature-b-design.md", :failed)

    # Visit list view
    {:ok, view, html} = live(conn, "/projects/test-project")

    # Should see both design docs
    assert html =~ "feature-a-design.md"
    assert html =~ "feature-b-design.md"

    # Feature A should be expanded (has running pipeline)
    assert html =~ short_id(run1.id)
    assert html =~ short_id(run2.id)

    # Click on running pipeline
    {:ok, detail_view, detail_html} =
      view
      |> element("a[href*='#{run2.id}']")
      |> render_click()
      |> follow_redirect(conn)

    # Should be on detail page
    assert detail_html =~ "Back to pipelines"
    assert detail_html =~ "Pipeline Progress"

    # Click back
    {:ok, _list_view, list_html} =
      detail_view
      |> element("a", "Back to pipelines")
      |> render_click()
      |> follow_redirect(conn)

    # Should be back on list
    assert list_html =~ "Design Documents"
  end

  defp create_run(project_path, template_source, status) do
    node_status = if status == :running, do: :running, else: status

    node = %ExecutionGraph.Node{
      id: "exec-#{:rand.uniform(100_000)}",
      node_type: "write-plan",
      status: node_status
    }

    graph = %ExecutionGraph{
      id: "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}",
      template_source: template_source,
      commit_sha: "abc123#{:rand.uniform(1000)}",
      started_at: DateTime.utc_now(),
      nodes: %{node.id => node},
      edges: [],
      root_node: node.id
    }

    :ok = GraphPersistence.save(project_path, graph)
    graph
  end

  defp short_id("run-" <> rest), do: "run-#{String.slice(rest, 0, 8)}"
end
```

**Step 2: Run the integration test**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/pipeline_visibility_integration_test.exs --seed 0`
Expected: PASS

**Step 3: Run all tests**

Run: `mix test`
Expected: All tests pass

**Step 4: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_visibility_integration_test.exs
git commit -m "test: add pipeline visibility integration test"
```

---

## Task 12: Clean up and final verification

**Step 1: Run full test suite**

```bash
mix test
```

Expected: All tests pass

**Step 2: Manual verification**

1. Start the server: `mix phx.server`
2. Navigate to a project
3. Verify list view shows design docs
4. Verify clicking "Run" starts a pipeline
5. Verify clicking a run navigates to detail view
6. Verify "Back to pipelines" returns to list

**Step 3: Final commit**

```bash
git add -A
git commit -m "chore: pipeline visibility feature complete"
```
