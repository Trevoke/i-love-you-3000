# Unified Work Execution Architecture

## Problem

PipelineExecutor has three parallel tracking systems that don't align:

1. **Graph-based**: `active_nodes` + `node_outputs`
2. **Parallel Groups**: `WorkUnit` inside `ParallelGroup`
3. **Legacy Fan-out**: `active_workers` + `worker_outputs` + `pending_beads` + `completed_beads`

Fake IDs are constructed (`"pipeline-#{graph.id}-#{node.id}"`) instead of mapping to real work unit IDs. "Bead" and "WorkUnit" and "execution node" are used interchangeably for overlapping but distinct concepts.

## Design

### Core Concept: Work Unit

One abstraction. A work unit has dependencies, a type, a parent for grouping, and a data payload.

```elixir
defmodule Orchestrator.WorkUnit do
  defstruct [
    :id,              # Unique identifier (real, not fabricated)
    :title,           # Human-readable description
    :type,            # :research | :implement | :test | :review | :merge | :assess | :complete
    :parent,          # Parent work unit ID (grouping only, never executed)
    :blocked_by,      # [work_unit_id] - must complete before this can start
    :data,            # Work-specific payload (prompt, context, config)
    status: :pending, # :pending | :running | :completed | :failed
    :assigned_to,     # Container ID when claimed
    :output,          # Result data when completed
    :error            # Error info if failed
  ]
end
```

Rules:
- A unit is **ready** when `status == :pending` AND all `blocked_by` units are `:completed`.
- A **parent** is never executed. It is purely a grouping.
- A parent is **complete** when all its children have terminal status (`:completed` or `:failed`).
- Beads (`.beads/issues.jsonl`) are the persistence layer. WorkUnit is the runtime abstraction.

### Three Phases

#### Phase 1: Work Definer

Produces work units with dependencies and types. This is any DAG node whose job is to define work for others (e.g., the "create-beads" skill, or a planning agent).

Input: Design doc, implementation plan, or upstream output.
Output: Work units written to a discoverable location with unique IDs, `blocked_by` relationships, types, and data payloads.

#### Phase 2: Work Executor

Simple loop with max concurrency:

1. Find ready units (pending + all `blocked_by` completed).
2. Spawn agents up to `max_agents - active_count`.
3. On agent complete: mark unit completed/failed, store output, check if any parent groupings are now complete, find newly ready units, spawn more.
4. Repeat until no ready units AND no active agents.

The executor does not need to know DAG structure. It processes work units until none are ready.

#### Phase 3: Work Completer

Activated when the root grouping completes (all children terminal, no parent above).

Receives all leaf outputs, stats, and the full work unit tree. The completer is itself a work unit (type `:complete`) that the executor spawns when root completes. What it does is project/DAG-dependent.

### Nested Grouping Model

Work units form a tree via `parent`. Dependencies form a DAG via `blocked_by`. Together they support:

**Fan-out** (one produces many parallel):
```
root
├── implement-a (no blocked_by, runs in parallel)
├── implement-b (no blocked_by, runs in parallel)
└── implement-c (no blocked_by, runs in parallel)
```

**Fan-in** (many converge to one):
```
root
├── implement-a
├── implement-b
├── implement-c
└── merge (blocked_by: [implement-a, implement-b, implement-c])
```

**Nested groupings** (sub-tasks within a unit):
```
root
├── implement-auth (parent grouping)
│   ├── scaffold-db
│   ├── write-migration (blocked_by: [scaffold-db])
│   └── add-endpoints (blocked_by: [write-migration])
├── implement-api (parent grouping)
│   ├── design-routes
│   └── implement-routes (blocked_by: [design-routes])
└── merge (blocked_by: [implement-auth, implement-api])
```

Parent completion bubbles up: when all children of `implement-auth` complete, `implement-auth` itself becomes complete, which may unblock `merge`.

### Dynamic Work Creation via Assessor Agent

Agents do not directly create work units. When an agent determines more work is needed, it declares a request. The executor spawns an **assessor agent** to evaluate independently.

The assessor:
- Runs in its own sandbox with its own skill.
- Has access to the beads pool, the core branch, the requesting agent's branch (which may or may not be merged), and the design doc.
- Decides: is this valid work? Already done? Overlaps with existing units? Right scope?
- Its output IS the new work units (or nothing, if rejected).

Flow:
```
Agent completes, declares "I think we need X, Y, Z"
    |
    v
Executor creates assessor work unit:
  assess-followup (type: :assess, blocked_by: [completed-agent])
    data: {
      requesting_unit: "implement-auth",
      requested_units: [...],
      agent_branch: "worktree/implement-auth",
      core_branch: "main"
    }
    |
    v
Assessor runs, creates/rejects units:
  write-migration (blocked_by: [assess-followup])  <- approved
  add-endpoints (blocked_by: [assess-followup])     <- approved
  (rejected 1 of 3 as already done on core)
```

No special "spawn_units" mechanism needed. The assessor is just another work unit that happens to create children. Same feedback loop, same model.

### Completion Contracts

| From | To | Contract |
|------|-----|----------|
| Work Definer | Executor | `[WorkUnit]` with deps and types |
| Executor | Fan-in | `WorkOutput` per completed unit |
| Fan-in | Next step | Parent marked complete, `blocked_by` unblocks |
| Leaf nodes | Completer | All terminal outputs + stats + tree |

WorkOutput produced per unit:
```elixir
%WorkOutput{
  work_unit_id: "implement-auth-scaffold",
  status: :success,
  result: %{...},    # actual output data
  error: nil,
  started_at: ~U[...],
  completed_at: ~U[...],
  container_id: "orchestrator-1738..."
}
```

### UI

The left panel becomes a collapsible work unit tree:

```
▼ root-task                              ● completed
  ├── brainstorm                         ● completed
  ├── write-plan                         ● completed
  ├── create-beads                       ● completed
  ▼ implement-auth                       ◐ 2/3 done
  │ ├── scaffold-db                      ● completed
  │ ├── write-migration                  ◉ running
  │ └── add-endpoints                    ○ pending (blocked)
  ▼ implement-api                        ◐ 1/2 done
  │ ├── design-routes                    ● completed
  │ └── implement-routes                 ◉ running
  ├── assess-ui-followup                 ○ pending
  └── merge                              ○ blocked
```

Key behaviors:
- Collapsible nesting (click parent to expand/collapse).
- Live growth: new units animate in when assessor creates them.
- Status bubbles up: parent shows aggregate (2/3 done, etc.).
- Click any unit to open agent detail in the right panel.
- Blocked units show what they're waiting on.
- Each branch can be extended with image-builder and assessor nodes.
- Existing behaviors preserved: side chat window, clickable agent names, agent detail slide-out.

What changes from current UI:
- `PipelineProgress` renders a tree, not a flat node list.
- `ParallelGroupPanel` goes away. Parallel work is siblings under a parent.
- The tree IS the progress view.

## What This Replaces

| Current | Replaced By |
|---------|-------------|
| `Bead` struct | Persistence layer for `WorkUnit` |
| `WorkUnit` struct (with `current_node`) | New `WorkUnit` (with `parent` + `blocked_by`) |
| `ParallelGroup` | Parent groupings in the work unit tree |
| `ExecutionGraph` | Work unit tree + `blocked_by` DAG |
| `active_nodes` in PipelineExecutor | `active` map in Work Executor |
| `active_workers` / `pending_beads` / `completed_beads` | Gone. Single work unit pool |
| `node_outputs` / `worker_outputs` | `WorkOutput` per unit |
| Fabricated bead IDs | Real work unit IDs throughout |
