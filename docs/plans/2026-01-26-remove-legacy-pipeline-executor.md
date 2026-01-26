# Remove Legacy PipelineExecutor Code Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Remove all legacy DAG-based execution code from PipelineExecutor, leaving only the ExecutionGraph-based implementation.

**Architecture:** The PipelineExecutor currently has two parallel execution paths: legacy (DAG-based with `current_node`/`current_agent_id`) and graph-based (ExecutionGraph with `active_nodes`). We'll migrate the remaining legacy usages to graph-based, then delete all legacy code. Each task is independent and can be committed separately.

**Tech Stack:** Elixir, Phoenix LiveView, ExUnit

---

## Prerequisites

Before starting, verify all tests pass:
```bash
mix test apps/orchestrator/test apps/orchestrator_web/test --max-failures=3
```

---

## Task 1: Fix approve_checkpoint to use graph-based advancement

The `approve_checkpoint` handler still uses legacy `:advance_to_next_node`. Update it to use the graph-aware `advance_to_next/1` helper.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:304-307`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs` in a new describe block:

```elixir
describe "approve_checkpoint/1" do
  alias Orchestrator.ExecutionGraph

  test "sends :start_next_runnable when graph is present" do
    graph = ExecutionGraph.new(template_source: "test")

    node1 = %ExecutionGraph.Node{
      id: "exec-node1",
      node_type: "step-1",
      agent_config: "test-agent",
      status: :completed
    }

    node2 = %ExecutionGraph.Node{
      id: "exec-node2",
      node_type: "step-2",
      agent_config: "test-agent",
      status: :pending
    }

    graph = %{graph |
      nodes: %{"exec-node1" => node1, "exec-node2" => node2},
      edges: [%ExecutionGraph.Edge{from: "exec-node1", to: "exec-node2"}],
      root_node: "exec-node1"
    }

    state = %PipelineExecutor{
      project_path: "/tmp/test",
      graph: graph,
      status: :paused,
      active_nodes: %{},
      dag: %{nodes: [], edges: []},
      current_node: nil,
      current_agent_id: nil,
      completed_nodes: [],
      node_outputs: %{},
      worker_outputs: %{},
      active_workers: %{},
      pending_beads: []
    }

    {:noreply, new_state} = PipelineExecutor.handle_cast(:approve_checkpoint, state)

    assert new_state.status == :running
    assert_receive :start_next_runnable
    refute_receive :advance_to_next_node
  end
end
```

**Step 2: Run test to verify it fails**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only "approve_checkpoint" -v
```

Expected: FAIL - receives `:advance_to_next_node` instead of `:start_next_runnable`

**Step 3: Write minimal implementation**

Modify `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` lines 304-307:

```elixir
@impl true
def handle_cast(:approve_checkpoint, %{status: :paused} = state) do
  # Resume by starting next node (graph-aware)
  advance_to_next(state)
  {:noreply, %{state | status: :running}}
end
```

**Step 4: Run test to verify it passes**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only "approve_checkpoint" -v
```

Expected: PASS

**Step 5: Run full test suite**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

Expected: All tests pass

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "refactor: use graph-aware advancement in approve_checkpoint"
```

---

## Task 2: Fix abort handler to use active_nodes instead of current_agent_id

The abort handler uses `state.current_agent_id` to stop the agent. Update it to stop all agents in `active_nodes`.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:314-339`

**Step 1: Write the failing test**

Add to the test file:

```elixir
describe "abort/1" do
  test "stops all agents in active_nodes" do
    # Start a mock supervisor that tracks stop calls
    test_pid = self()

    {:ok, mock_supervisor} = Agent.start_link(fn -> [] end)

    # We can't easily mock SandboxSupervisor.stop_container, so we test behavior
    # by checking the state transitions instead

    graph = ExecutionGraph.new(template_source: "test")
    node1 = %ExecutionGraph.Node{
      id: "exec-node1",
      node_type: "step-1",
      agent_config: "test-agent",
      status: :running,
      container_id: "container-1"
    }

    graph = %{graph |
      nodes: %{"exec-node1" => node1},
      edges: [],
      root_node: "exec-node1"
    }

    state = %PipelineExecutor{
      project_path: System.tmp_dir!(),
      graph: graph,
      status: :running,
      active_nodes: %{"exec-node1" => "container-1"},
      dag: %{nodes: [], edges: []},
      current_node: nil,
      current_agent_id: nil,  # Not set - using active_nodes instead
      supervisor: mock_supervisor,
      completed_nodes: [],
      node_outputs: %{},
      worker_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      pubsub: nil
    }

    # Abort should work even without current_agent_id
    {:stop, :normal, final_state} = PipelineExecutor.handle_cast(:abort, state)

    assert final_state.status == :failed

    Agent.stop(mock_supervisor)
  end
end
```

**Step 2: Run test to verify current behavior**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only "abort" -v
```

**Step 3: Update abort handler**

Modify `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` lines 314-339:

```elixir
@impl true
def handle_cast(:abort, state) do
  # Stop all agents in active_nodes (graph-based)
  Enum.each(state.active_nodes, fn {_node_id, container_id} ->
    SandboxSupervisor.stop_container(state.supervisor, container_id)
  end)

  # Also stop legacy current_agent_id if set (backward compat during migration)
  if state.current_agent_id && !Map.has_key?(state.active_nodes, state.current_agent_id) do
    SandboxSupervisor.stop_container(state.supervisor, state.current_agent_id)
  end

  # Mark graph as failed and persist
  new_graph = if state.graph do
    # Mark any running nodes as failed
    Enum.reduce(state.graph.nodes, state.graph, fn {node_id, node}, graph ->
      if node.status == :running do
        ExecutionGraph.mark_failed(graph, node_id, :aborted)
      else
        graph
      end
    end)
  else
    state.graph
  end

  if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)

  broadcast_state_change(state, :aborted)

  {:stop, :normal, %{state | status: :failed, graph: new_graph}}
end
```

**Step 4: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "refactor: abort handler stops all active_nodes agents"
```

---

## Task 3: Remove legacy success handler

The legacy success handler (lines 452-494) is now unused because the graph-based handler (lines 433-449) matches first when `active_nodes` is populated.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:452-494`

**Step 1: Verify graph-based handler covers all cases**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs -v
```

All tests should pass with current code.

**Step 2: Delete legacy success handler**

Remove lines 452-494 (the handler with guard `when agent_id == state.current_agent_id`):

```elixir
# DELETE THIS ENTIRE BLOCK:
# Legacy handler - kept for backward compatibility
# Will be removed once graph-based execution is fully migrated
@impl true
def handle_info(
      {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
      state
    )
    when agent_id == state.current_agent_id do
  # ... all code until the closing `end`
end
```

**Step 3: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

Expected: All tests pass (graph-based handler handles everything)

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove legacy success handler"
```

---

## Task 4: Remove legacy failure handler

The legacy failure handler (lines 521-533) is covered by the graph-based handler.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:521-533`

**Step 1: Delete legacy failure handler**

Remove the handler with guard `when agent_id == state.current_agent_id and subtype in [...]`:

```elixir
# DELETE THIS ENTIRE BLOCK:
# Legacy handler - kept for backward compatibility
# Will be removed once graph-based execution is fully migrated
@impl true
def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => subtype}}, state)
    when agent_id == state.current_agent_id and
           subtype in ["error_max_turns", "error_during_execution"] do
  handle_agent_failure(state, subtype)
end
```

**Step 2: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 3: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove legacy failure handler"
```

---

## Task 5: Remove legacy agent_stopped handler

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:605-610`

**Step 1: Delete legacy agent_stopped handler**

Remove:

```elixir
# DELETE THIS ENTIRE BLOCK:
# Legacy handler for agent_stopped when not using graph-based execution
@impl true
def handle_info({:agent_stopped, container_id}, state)
    when container_id == state.current_agent_id do
  handle_agent_stopped_legacy(state)
end
```

**Step 2: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 3: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove legacy agent_stopped handler"
```

---

## Task 6: Remove handle_agent_stopped_legacy function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:618-643`

**Step 1: Delete the function**

Remove the entire `handle_agent_stopped_legacy/1` function.

**Step 2: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 3: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove handle_agent_stopped_legacy function"
```

---

## Task 7: Remove :advance_to_next_node and :start_current_node handlers

These are only used by the legacy flow which is now removed.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Delete :start_current_node handler**

Remove lines 343-354:

```elixir
# DELETE:
@impl true
def handle_info(:start_current_node, state) do
  case start_node(state, state.current_node) do
    {:ok, agent_id} ->
      {:noreply, %{state | current_agent_id: agent_id}}

    {:error, reason} ->
      Logger.error("Failed to start node #{state.current_node}: #{inspect(reason)}")
      new_graph = maybe_mark_failed(state.graph, state.current_node, reason)
      if new_graph, do: :ok = GraphPersistence.save(state.project_path, new_graph)
      broadcast_state_change(state, {:node_failed, state.current_node, reason})
      {:noreply, %{state | graph: new_graph || state.graph, status: :failed}}
  end
end
```

**Step 2: Delete :advance_to_next_node handler**

Remove lines 398-414:

```elixir
# DELETE:
@impl true
def handle_info(:advance_to_next_node, state) do
  next_node = find_next_node(state.dag, state.current_node)

  if next_node do
    completed = [state.current_node | state.completed_nodes]
    state = %{state | current_node: next_node.id, completed_nodes: completed}

    send(self(), :start_current_node)
    {:noreply, state}
  else
    # Pipeline complete
    completed = [state.current_node | state.completed_nodes]

    :ok = GraphPersistence.save(state.project_path, state.graph)
    broadcast_state_change(state, :completed)
    {:noreply, %{state | status: :completed, current_node: nil, completed_nodes: completed}}
  end
end
```

**Step 3: Update advance_to_next/1 helper to only use graph-based**

Simplify `advance_to_next/1`:

```elixir
# Change from:
defp advance_to_next(%{graph: graph} = _state) when graph != nil do
  send(self(), :start_next_runnable)
end

defp advance_to_next(_state) do
  send(self(), :advance_to_next_node)
end

# To:
defp advance_to_next(_state) do
  send(self(), :start_next_runnable)
end
```

**Step 4: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove legacy message handlers"
```

---

## Task 8: Remove legacy DAG helper functions

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:697-714`

**Step 1: Delete DAG helper functions**

Remove:
- `find_first_node/1` (lines 697-701)
- `find_node/2` (lines 703-705)
- `find_edge_from/2` (lines 707-709)
- `find_next_node/2` (lines 711-714)

**Step 2: Delete start_node/2 function**

This function uses `find_node(state.dag, node_id)`. Remove it (around line 716-740).

**Step 3: Run tests**

```bash
mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
```

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor: remove legacy DAG helper functions"
```

---

## Task 9: Remove legacy struct fields

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:14-34`

**Step 1: Update defstruct**

Change from:

```elixir
defstruct [
  :project_path,
  :design_doc,
  :run_id,
  :graph,              # ExecutionGraph (replaces :dag, :current_node, :completed_nodes)
  :current_node,       # KEEP for now - will be removed in later task
  :current_agent_id,   # KEEP for now
  :dag,                # KEEP for now - will be removed in later task
  :supervisor,
  :pubsub,
  :max_workers,
  :rebuild_task,
  :failed_node,
  status: :running,
  completed_nodes: [],  # KEEP for now
  active_nodes: %{},    # %{exec_node_id => container_id} for parallel execution
  node_outputs: %{},
  worker_outputs: %{},
  active_workers: %{},
  pending_beads: []
]
```

To:

```elixir
defstruct [
  :project_path,
  :design_doc,
  :run_id,
  :graph,
  :supervisor,
  :pubsub,
  :max_workers,
  :rebuild_task,
  :failed_node,
  status: :running,
  active_nodes: %{},
  node_outputs: %{},
  worker_outputs: %{},
  active_workers: %{},
  pending_beads: []
]
```

**Step 2: Update all test states**

Search and update all test `%PipelineExecutor{}` structs to remove:
- `dag: %{nodes: [], edges: []}`
- `current_node: ...`
- `current_agent_id: ...`
- `completed_nodes: []`

**Step 3: Run tests**

```bash
mix test apps/orchestrator/test
```

Fix any remaining references to removed fields.

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/
git commit -m "refactor: remove legacy struct fields from PipelineExecutor"
```

---

## Task 10: Remove @pipeline_run redundancy in DashboardLive

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Remove @pipeline_run assign**

Change lines where both are assigned:

```elixir
# Change from:
|> assign(:graph, graph)
|> assign(:pipeline_run, graph)

# To:
|> assign(:graph, graph)
```

**Step 2: Update template references**

Change `@pipeline_run` to `@graph` in the template (around lines 155-160, 206).

**Step 3: Remove legacy get_node_status clause**

Remove lines 717-725:

```elixir
# DELETE:
# Handle legacy PipelineRun struct (backwards compat)
defp get_node_status(run, node_id) do
  cond do
    node_id == run.current_node and run.status == :running -> :running
    node_id == run.current_node and run.status == :failed -> :failed
    node_id == run.current_node and run.status == :rebuilding -> :rebuilding
    node_id in run.completed_nodes -> :completed
    true -> :pending
  end
end
```

**Step 4: Remove legacy get_design_doc clause**

Remove line 703:

```elixir
# DELETE:
defp get_design_doc(%{design_doc: doc}), do: doc
```

**Step 5: Run tests**

```bash
mix test apps/orchestrator_web/test
```

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "refactor: remove @pipeline_run redundancy in DashboardLive"
```

---

## Task 11: Remove legacy mode from PipelineProgress

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`

**Step 1: Remove run prop handling**

Remove:
- `has_run?/1` function (lines 139-141)
- `node_box/1` component (lines 199-217)
- `node_status/2` function (lines 230-238)
- The `has_run?(assigns)` branch in render (lines 97-122)

**Step 2: Remove run prop from component**

Update the component to only accept `graph` prop.

**Step 3: Update DashboardLive to not pass run prop**

Remove `run={@pipeline_run}` from the PipelineProgress component call.

**Step 4: Run tests**

```bash
mix test apps/orchestrator_web/test
```

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "refactor: remove legacy mode from PipelineProgress component"
```

---

## Task 12: Final cleanup and verification

**Step 1: Search for any remaining legacy references**

```bash
grep -rn "current_node\|current_agent_id\|completed_nodes\|:dag\|pipeline_run\|PipelineRun" apps/orchestrator*/lib apps/orchestrator*/test
```

Fix any remaining references.

**Step 2: Run full test suite**

```bash
mix test
```

**Step 3: Update moduledoc**

Update the PipelineExecutor moduledoc to remove references to legacy execution.

**Step 4: Final commit**

```bash
git add -A
git commit -m "refactor: complete legacy code removal from PipelineExecutor"
```

---

## Summary

| Task | Description | Lines Removed (approx) |
|------|-------------|----------------------|
| 1 | Fix approve_checkpoint | 0 (behavior change) |
| 2 | Fix abort handler | 0 (behavior change) |
| 3 | Remove legacy success handler | ~45 lines |
| 4 | Remove legacy failure handler | ~15 lines |
| 5 | Remove legacy agent_stopped handler | ~6 lines |
| 6 | Remove handle_agent_stopped_legacy | ~25 lines |
| 7 | Remove legacy message handlers | ~30 lines |
| 8 | Remove DAG helper functions | ~25 lines |
| 9 | Remove legacy struct fields | ~10 lines |
| 10 | Remove @pipeline_run redundancy | ~15 lines |
| 11 | Remove legacy PipelineProgress | ~40 lines |
| 12 | Final cleanup | varies |

**Total estimated removal: ~200+ lines of legacy code**
