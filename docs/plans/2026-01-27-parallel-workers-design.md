# Parallel Workers Design

## Overview

**Problem:** The current UI shows pipeline nodes but not the parallel workers executing within them. When a fan-out node spawns multiple workers processing units of work, users can't see progress, active workers, or queue status.

Additionally, the current executor processes all units through one stage before advancing to the next. We want an assembly line model where each unit progresses independently through stages.

**Solution:**

1. Introduce "parallel groups" - marked subgraphs that process units of work concurrently
2. Units flow through group nodes independently (assembly line execution)
3. UI expands parallel groups to show active units per node with progress indicators

**Success criteria:**
- Can define parallel groups in DAG
- Units flow through group independently (assembly line)
- UI shows active units per node with progress
- Failed units don't block others, can retry manually

## Parallel Group Concept

A parallel group is a marked subgraph in the DAG that processes units of work independently and concurrently. Each unit flows through the group's nodes like an assembly line.

### DAG Definition

```json
{
  "nodes": [
    {"id": "create-beads", "agent_config": "create-beads", "produces_work": true},
    {"id": "worker", "agent_config": "worker", "parallel_group": "bead-processing"},
    {"id": "code-review", "agent_config": "code-review", "parallel_group": "bead-processing"},
    {"id": "finish-dev", "agent_config": "finish-dev", "parallel_group": "bead-processing"},
    {"id": "merge-results", "agent_config": "merge"}
  ],
  "parallel_groups": {
    "bead-processing": {
      "max_concurrency": 3,
      "entry_node": "worker",
      "exit_node": "finish-dev"
    }
  }
}
```

### Behavior

- `create-beads` outputs N items → N units of work enter the group
- Up to `max_concurrency` agents run simultaneously across all nodes in the group
- Each unit progresses independently: unit A could be in finish-dev while unit B is in worker
- Group completes when all N units exit the exit node (success or failure)
- Failures don't block other units

## Execution Model

### Unit of Work Lifecycle

1. Producer node (`creates_work: true`) completes → outputs list of items
2. Each item becomes a `WorkUnit` with:
   - `id` - unique identifier
   - `data` - the item payload (e.g., bead file path)
   - `current_node` - where it is in the group (starts at entry node)
   - `status` - pending/running/completed/failed
3. Units queue for execution at their current node

### Scheduling

- Scheduler maintains a queue of work units ready to run
- When capacity is available (active < max_concurrency), picks next unit and spawns agent for its `current_node`
- When agent completes successfully: advance unit to next node in group, re-queue it
- When agent fails: mark unit as failed, don't re-queue (but don't block others)
- When unit exits the group: mark complete, check if all units done

### Example

With 3 beads and max_concurrency=2:

```
t0: [A:worker, B:worker]     C waiting
t1: A finishes worker        [A:code-review, B:worker]  C still waiting
t2: B finishes worker        [A:code-review, C:worker]  B queued for code-review
t3: A finishes code-review   [B:code-review, C:worker]  A queued for finish-dev
...
```

## UI Visualization

### Pipeline Progress Panel

When a parallel group is active, expand the entry node to show:

```
┌─────────────────────────────────────┐
│ ● create-beads          ✓ completed │
├─────────────────────────────────────┤
│ ◉ bead-processing       2/3 active  │  ← group header (clickable to collapse)
│   │                     5/10 done   │
│   ├── ● worker                      │
│   │   └── unit-7        running     │  ← active unit
│   ├── ● code-review                 │
│   │   └── unit-4        running     │
│   └── ○ finish-dev                  │
│       └── (3 queued)                │  ← waiting units
├─────────────────────────────────────┤
│ ○ merge-results         pending     │
└─────────────────────────────────────┘
```

### What's Shown

- Group header with concurrency (2/3 active) and progress (5/10 done)
- Each node in the group with its active units listed underneath
- Queued units shown as count at their target node
- Clicking a unit opens the agent panel for that agent

### Collapsed View

```
│ ◉ bead-processing       2/3 | 5/10  │
```

Just the summary when details aren't needed.

## Data Flow

### PipelineExecutor State

```elixir
%{
  parallel_groups: %{
    "bead-processing" => %{
      max_concurrency: 3,
      entry_node: "worker",
      exit_node: "finish-dev",
      work_units: %{
        "unit-1" => %{id: "unit-1", data: %{...}, current_node: "finish-dev", status: :completed},
        "unit-2" => %{id: "unit-2", data: %{...}, current_node: "code-review", status: :running, container_id: "agent-abc"},
        "unit-3" => %{id: "unit-3", data: %{...}, current_node: "worker", status: :running, container_id: "agent-def"},
        ...
      }
    }
  }
}
```

### PubSub Events

```elixir
# When unit starts at a node
{:work_unit_started, run_id, group_id, unit_id, node_id, container_id}

# When unit advances to next node
{:work_unit_advanced, run_id, group_id, unit_id, from_node, to_node}

# When unit completes or fails
{:work_unit_finished, run_id, group_id, unit_id, status}  # :completed | :failed

# Group completion
{:parallel_group_finished, run_id, group_id, stats}
```

LiveView receives events → updates assigns → re-renders progress panel.

## Error Handling

### Unit Failure

- Agent fails → unit marked as `:failed` with error info
- Unit removed from active queue, doesn't block others
- UI shows failed unit with red indicator, clickable to see error
- Other units continue processing

### Retry Behavior

- Failed units can be retried manually from UI (click unit → "Retry" button)
- Retry resets unit to its `current_node` and re-queues it
- No automatic retry (user decides)

### Group Failure Modes

- All units fail → group marked failed, pipeline continues to next node (if any)
- Some units fail → group completes with partial success, downstream node receives only successful outputs
- Timeout (optional) → if a unit is stuck, user can manually fail it

### UI Indicators

```
│ ◉ bead-processing       1/3 | 7/10 ⚠️ 2 failed │
│   ├── ● worker                                  │
│   │   └── unit-9        running                 │
│   ├── ✗ code-review                             │
│   │   └── unit-5        failed (click to retry) │
```

## Out of Scope

| Feature | Reason |
|---------|--------|
| Per-node concurrency limits | Per-group limit is simpler, can add later |
| Automatic retry | Manual retry keeps user in control |
| Priority ordering of units | FIFO is fine to start |
| Nested parallel groups | Complexity, not needed yet |
| Dynamic concurrency adjustment | Fixed at group definition |
| Partial fan-in (subset joins) | Defer to future |

## Implementation

### Files to Create

| File | Purpose |
|------|---------|
| `apps/orchestrator/lib/orchestrator/work_unit.ex` | WorkUnit struct and helpers |
| `apps/orchestrator/lib/orchestrator/parallel_group.ex` | Parallel group state management |

### Files to Modify

| File | Change |
|------|--------|
| `apps/orchestrator/lib/orchestrator/dag.ex` | Parse parallel_group and produces_work fields |
| `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` | Add parallel group scheduling logic |
| `apps/orchestrator_web/.../live/pipeline_detail_live.ex` | Handle new PubSub events |
| `apps/orchestrator_web/.../live/components/pipeline_progress.ex` | Render expanded parallel groups |
