# Pipeline Supervision Design

## Overview

**Problem:** Two related architectural issues cause pipeline execution to fail unexpectedly:

1. PipelineExecutor is started from LiveView via `start_link`, creating an implicit link. When the LiveView dies (user navigates away, browser closes, Bandit timeout), the PipelineExecutor dies too, orphaning any running Docker containers.

2. LiveView mount callbacks perform blocking file I/O (loading graphs, scanning runs, DETS access), which prevents the WebSocket from responding to heartbeats, causing Bandit timeouts.

**Solution:**

1. Move PipelineExecutor under a persistent supervisor within the project supervision tree. Use a Registry to find running executors by run_id instead of storing PIDs in socket state.

2. Make LiveView mounts async - return immediately with a loading state, then load data via `handle_info` after the WebSocket is established.

**Success criteria:**

- Pipelines continue running when users close their browser
- Pipelines continue running when users navigate away
- LiveView mounts complete in <50ms (no blocking I/O)
- Users can reconnect to view an in-progress pipeline

## Supervision Structure

### Current

```
Orchestrator.Supervisor
├── Registry (ProjectRegistry)
├── SandboxSupervisor
└── ProjectsSupervisor (DynamicSupervisor)
    └── ProjectSupervisor (per project)
        └── BeadsWatcher
```

### New

```
Orchestrator.Supervisor
├── Registry (ProjectRegistry)
├── Registry (PipelineRegistry)        ← NEW
├── SandboxSupervisor
└── ProjectsSupervisor (DynamicSupervisor)
    └── ProjectSupervisor (per project)
        ├── BeadsWatcher
        └── PipelineSupervisor (DynamicSupervisor)  ← NEW
            └── PipelineExecutor (per run)
```

### Lifecycle

- PipelineSupervisor starts when project is accessed (via `Orchestrator.start_project/1`)
- PipelineExecutor is started via `DynamicSupervisor.start_child(PipelineSupervisor, ...)`
- PipelineExecutor registers itself in PipelineRegistry with key = run_id
- When executor completes/fails, it terminates normally and is removed from registry

## API

New module `Orchestrator.Pipelines` provides a public facade:

```elixir
# Start a new pipeline (called from LiveView)
Orchestrator.Pipelines.start(project_path, design_doc, opts \\ [])
# => {:ok, run_id} | {:error, reason}

# Find a running pipeline
Orchestrator.Pipelines.find(run_id)
# => {:ok, pid} | :not_running

# List running pipelines for a project
Orchestrator.Pipelines.list_running(project_path)
# => [%{run_id: "run-...", pid: #PID<...>}, ...]

# Stop a running pipeline
Orchestrator.Pipelines.stop(run_id)
# => :ok | {:error, :not_running}
```

### LiveView Usage

| Before | After |
|--------|-------|
| `PipelineExecutor.start_link(opts)` | `Orchestrator.Pipelines.start(path, doc)` |
| `socket.assigns.pipeline_executor` | `Orchestrator.Pipelines.find(run_id)` |
| `GenServer.call(pid, ...)` | `Orchestrator.Pipelines.find(run_id)` then call |

## Async Mount Pattern

Mount returns immediately with loading state, then fetches data asynchronously.

```elixir
def mount(%{"project_name" => project_name, "run_id" => run_id}, _session, socket) do
  project_path = get_project_path(project_name)

  if connected?(socket) do
    send(self(), {:load_data, project_path, run_id})
    Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
  end

  {:ok, assign(socket,
    loading: true,
    project_name: project_name,
    project_path: project_path,
    run_id: run_id,
    graph: nil,
    activity: []
  )}
end

def handle_info({:load_data, project_path, run_id}, socket) do
  graph = GraphPersistence.load(project_path, run_id)
  containers = Store.load_containers(project_path)
  # ... etc

  {:noreply, assign(socket, loading: false, graph: graph, ...)}
end
```

### Loading UI

```elixir
def render(assigns) do
  ~H"""
  <div :if={@loading} class="flex items-center justify-center h-screen">
    <div class="animate-spin h-8 w-8 border-4 border-cyan-400 border-t-transparent rounded-full" />
  </div>
  <div :if={!@loading}>
    <!-- existing UI -->
  </div>
  """
end
```

## Error Handling

### LiveView tries to find executor that doesn't exist

```elixir
case Orchestrator.Pipelines.find(run_id) do
  {:ok, pid} ->
    # Executor running, can send commands
  :not_running ->
    # Load from graph.json only (read-only view of completed/failed run)
end
```

No error - completed pipelines are viewable without a running executor.

### Executor crashes mid-pipeline

- Supervisor does NOT restart it (would lose context, cause duplicate work)
- Strategy: `:temporary` - crash is terminal
- Graph.json shows last persisted state
- User can start a new run if needed

### Project not found

```elixir
def handle_info({:load_data, project_path, run_id}, socket) do
  unless File.dir?(project_path) do
    {:noreply, socket |> put_flash(:error, "Project not found") |> redirect(to: "/")}
  else
    # ... load data
  end
end
```

### Run not found

```elixir
case GraphPersistence.load(project_path, run_id) do
  {:ok, graph} ->
    {:noreply, assign(socket, graph: graph, loading: false)}
  {:error, :not_found} ->
    {:noreply, socket |> put_flash(:error, "Run not found") |> redirect(to: "/projects/#{project_name}")}
end
```

## Implementation

### Files to create

| File | Purpose |
|------|---------|
| `apps/orchestrator/lib/orchestrator/pipelines.ex` | Public API facade |
| `apps/orchestrator/lib/orchestrator/pipeline_supervisor.ex` | DynamicSupervisor for executors |

### Files to modify

| File | Change |
|------|--------|
| `apps/orchestrator/lib/orchestrator/application.ex` | Add PipelineRegistry |
| `apps/orchestrator/lib/orchestrator/project_supervisor.ex` | Add PipelineSupervisor child |
| `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` | Register with PipelineRegistry on init |
| `apps/orchestrator_web/.../pipeline_list_live.ex` | Async mount, use Pipelines API |
| `apps/orchestrator_web/.../pipeline_detail_live.ex` | Async mount, use Pipelines API |

## Testing

- Unit tests for Pipelines module
- Integration test: start pipeline, kill LiveView, verify pipeline continues
- Integration test: mount completes fast (no timeout)

## Out of Scope

| Feature | Reason |
|---------|--------|
| Recovery after server restart | Deferred - adds significant complexity |
| Automatic retry of failed pipelines | User can manually start new run |
| Multiple simultaneous runs of same design doc | Current behavior preserved (allowed) |
| Pipeline cancellation improvements | Existing `stop_pipeline` mechanism sufficient |
| Persistent executor state beyond graph.json | Not needed without recovery |

### Server restart behavior

- Docker containers may keep running (external to Elixir)
- No executor to receive their completion messages
- graph.json shows nodes as "running" (stale)
- User sees stale state, can start new run
- Orphaned containers eventually timeout or can be manually cleaned

This is acceptable for now. Recovery can be a future enhancement.
