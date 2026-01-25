# Dynamic Execution Graph Design

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Replace static DAG execution with a dynamic execution graph that grows during pipeline runs, enabling automatic recovery from failures by inserting new nodes.

**Architecture:** Separate template (starting shape) from execution graph (what actually happens). Each node execution creates an ExecutionNode with UUID. Failures trigger graph expansion with recovery nodes, not cycles.

**Tech Stack:** Elixir, Phoenix LiveView, JSON persistence

---

## Core Concept

**Template** (static, lives in dag.json):
```
write-plan → create-beads → [fan-out] → workers → [fan-in] → verify
```

**Execution Graph** (dynamic, grows during run):
- Starts as a copy of the template
- Each node execution creates a concrete ExecutionNode with UUID
- When a node fails due to missing tool:
  1. The failed ExecutionNode stays (with its history)
  2. A new `image-builder` ExecutionNode is added below it
  3. A new instance of the same node type is added after image-builder
  4. Execution continues from the new image-builder

**Example flow:**
```
Template: write-plan → create-beads → workers

Run starts:
  exec-abc (write-plan) → exec-def (create-beads)
                                 ↓ fails: missing bd
                          exec-ghi (image-builder)
                                 ↓
                          exec-jkl (create-beads) → workers
```

---

## Data Model

### ExecutionNode

```elixir
defmodule Orchestrator.ExecutionGraph.Node do
  defstruct [
    :id,           # UUID: "exec-a1b2c3d4"
    :node_type,    # "write-plan", "create-beads", "image-builder"
    :agent_config, # which agent config to use
    :status,       # :pending | :running | :completed | :failed
    :container_id, # "agent-xyz" when spawned
    :started_at,
    :completed_at,
    :output,       # captured output JSON
    :error         # error info if failed
  ]
end
```

### ExecutionEdge

```elixir
defmodule Orchestrator.ExecutionGraph.Edge do
  defstruct [
    :from,     # UUID of source node
    :to,       # UUID of target node
    :fan_out   # boolean for parallel expansion
  ]
end
```

### ExecutionGraph

```elixir
defmodule Orchestrator.ExecutionGraph do
  defstruct [
    :id,              # run UUID
    :template_source, # "dag.json" or design doc path
    nodes: %{},       # %{uuid => Node}
    edges: [],        # [Edge]
    root_node: nil    # UUID of first node
  ]
end
```

### Key Operations

- `from_template(dag)` - creates initial graph from template
- `add_recovery_path(graph, failed_node_id, recovery_type)` - inserts image-builder + retry node
- `next_runnable(graph)` - finds next node(s) to execute
- `mark_completed(graph, node_id, output)` - updates node status
- `mark_failed(graph, node_id, error)` - updates node with failure

---

## Recovery Flow

When a node fails with `missing_tool`:

1. Node `exec-def` (create-beads) fails
   - status: :failed, error: {:missing_tool, "bd", "context"}

2. Orchestrator calls `add_recovery_path(graph, "exec-def", :missing_tool)`

3. `add_recovery_path` does:
   - Create new image-builder node: `exec-ghi`
   - Create new retry node (same type as failed): `exec-jkl`
   - Add edge: `exec-def → exec-ghi`
   - Add edge: `exec-ghi → exec-jkl`
   - Reconnect downstream: find edges from `exec-def` to next nodes, repoint them from `exec-jkl`

4. Orchestrator continues with `next_runnable(graph)`
   - Returns `exec-ghi` (image-builder)

5. Image builder completes
   - `next_runnable` returns `exec-jkl` (create-beads retry)

6. Retry succeeds
   - Continues to workers as normal

The graph grows but never cycles. Failed nodes stay as historical record.

---

## Persistence

Each run stored as:

```
.i-love-you-3000/
  runs/
    run-abc123/
      graph.json      # ExecutionGraph with all nodes/edges
      outputs/
        exec-def.json # Output from each node
        exec-ghi.json
```

---

## UI Changes

The `PipelineProgress` component renders a dynamic graph:

- **Completed nodes:** green, shows node_type and short UUID
- **Failed nodes:** red, clickable to see history
- **Running node:** blue pulse
- **Pending nodes:** gray
- **All edges rendered the same** (no visual distinction for recovery edges)

Clicking any node opens the agent panel with that node's container history.

---

## Executor Changes

**State changes:**

```elixir
# Old
defstruct [
  :dag,           # static template
  :current_node,  # single node ID
  completed_nodes: []
]

# New
defstruct [
  :graph,         # ExecutionGraph (dynamic, grows)
  :active_nodes   # %{uuid => container_id} - supports parallel execution
]
```

**Behavioral changes:**

1. **Initialization:** `ExecutionGraph.from_template(dag)` creates initial graph
2. **Node completion:** `mark_completed` then `next_runnable` to find what can run
3. **Failure handling:** `add_recovery_path` - graph handles structure, executor runs what's next
4. **Fan-out:** `next_runnable` returns multiple nodes when fan-out predecessor completes
5. **Persistence:** Graph saved after every state change

---

## Scope

**Building:**
- `Orchestrator.ExecutionGraph` module with Node, Edge, graph manipulation
- `Orchestrator.ExecutionGraph.Persistence` for saving/loading runs
- Updates to `PipelineExecutor` to use ExecutionGraph
- Updates to `PipelineProgress` component to render dynamic graph
- Fix for `open_agent_from_activity` to handle nodes without template node_type

**NOT building (YAGNI):**
- Multiple recovery types (only `missing_tool` for now)
- Manual graph editing UI
- Branching/conditional paths
- Undo/rollback of recovery additions
- Graph diffing or versioning

---

## Files

**Create:**
- `lib/orchestrator/execution_graph.ex`
- `lib/orchestrator/execution_graph/persistence.ex`

**Modify:**
- `lib/orchestrator/pipeline_executor.ex`
- `lib/orchestrator_web/live/components/pipeline_progress.ex`
- `lib/orchestrator_web/live/dashboard_live.ex`

**Delete:**
- `lib/orchestrator/pipeline_runs.ex` (absorbed into new module)
