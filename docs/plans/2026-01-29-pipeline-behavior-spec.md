# Pipeline Behavior Specification

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this spec task-by-task.

**Goal:** Define the complete intended behavior of the pipeline execution system — fan-out/fan-in, dynamic work creation, assessor agents, error recovery, UI display, and persistence.

**Supersedes:** This spec is the authoritative reference for pipeline behavior. It consolidates and replaces behavioral descriptions from all prior design documents (2026-01-18 through 2026-01-29).

---

## 1. Pipeline Lifecycle

At pipeline start, the executor loads the DAG template and creates one WorkUnit per node. All units start with `parent: nil` and `blocked_by` derived from DAG edges. The tree is initially flat.

The executor runs a greedy loop:

1. Find ready units (pending + all `blocked_by` completed).
2. Spawn agents up to max concurrency.
3. On completion, mark unit completed/failed, persist, broadcast.
4. Repeat.

Units progress through `pending → running → completed/failed`.

When a unit with a **fan-out edge** completes, the executor expands the next node into a parent grouping with children (see Section 3).

When no units are ready and no agents are active:
- All units terminal → pipeline **completed**.
- Any unit failed → pipeline **failed** (blocked units can't proceed).

---

## 2. Fan-Out Expansion

When the executor detects a completed unit whose outgoing edge has `fan_out: true`, it reads the unit's output to get the list of work items (bead IDs from `create-beads`, or similar). It then transforms the fan-out entry node into a parent grouping:

1. The entry node (e.g., `worker`) becomes a **parent** — it is never itself executed, only a grouping container.
2. For each bead, the executor creates a **chain of child units** replicating every node between fan-out and fan-in. For 5 beads with a `worker → code-review → finish-dev` group, that's 15 child units (3 per bead).
3. Each child's `parent` is set to the entry node ID (`worker`).
4. Within a bead's chain, `blocked_by` encodes ordering: `bead-1-code-review` is blocked by `bead-1-worker`.
5. The first unit in each chain is blocked by the fan-out source (`create-beads`).
6. The node after fan-in has its `blocked_by` updated to point at the parent (`worker`).

**Assembly-line execution**: Each bead progresses independently through its chain. Bead A can be at `finish-dev` while Bead B is still at `worker`.

**Max concurrency**: The parallel group config (`max_concurrency`) caps how many children of the fan-out parent can run simultaneously. When picking ready units belonging to a fan-out parent, the executor limits spawns to `max_concurrency - active_children_count`.

**Multiple fan-out/fan-in pairs**: A DAG can have multiple fan-out/fan-in boundaries. Each operates independently using the same expansion mechanism.

**Fan-out after fan-in**: If a second fan-out follows a fan-in node, each new parallel worker receives the fan-in node's output (which itself contains collected outputs from the previous fan-out).

---

## 3. Assessor Agent

When a bead chain completes and its output includes a follow-up work request (e.g., `{"needs_followup": [...]}`), the executor creates an **assessor work unit** as a child of the fan-out parent.

The assessor:
- Runs in its own sandbox with an assessor agent config.
- Receives: the requesting agent's output, the design doc, the current work tree state, and access to the codebase.
- Decides: is this valid work? Already done? Overlapping with existing units?
- Its output IS the new work units (or nothing, if rejected).

If the assessor approves new work, the executor adds those units as new children under the fan-out parent. Each new child gets its own chain (same nodes as the original beads). These new chains run through the assembly line just like the originals.

**One level only**: Original bead chains can request follow-up work. Assessor-created children cannot themselves request further follow-up. This keeps the tree bounded.

The fan-out parent does not complete until ALL children (original + assessor-created) reach terminal status.

---

## 4. Output Collection and Context Passing

Each unit writes its output to `.i-love-you-3000/runs/{run_id}/outputs/{unit-id}.json`. The executor reads this on completion and stores it as a `WorkOutput`.

Context injection works in layers:

**Sequential nodes** (pre-fan-out): Each node receives the design doc path plus all previous node outputs. `prep-image` sees `write-plan`'s output. `create-beads` sees both.

**Fan-out children**: Each bead chain receives the design doc, all pre-fan-out outputs, AND its specific bead data (ID, title, description, dependencies). Within a chain, each step sees the previous step's output for that bead. `bead-1-code-review` sees `bead-1-worker`'s output.

**Fan-in nodes** (post-fan-out): The node after fan-in receives the design doc, pre-fan-out outputs, AND the **collected outputs from all children** of the fan-out parent. All bead results, all review results, etc.

**Fan-out after fan-in**: Each new parallel worker receives everything the fan-in node received plus the fan-in node's own output.

---

## 5. UI Display and Ordering

The Pipeline Progress component renders a collapsible work unit tree.

**Ordering**: Execution order derived from `blocked_by` — topological sort so that units with no dependencies appear first, units blocked by everything appear last.

For root-level units: `write-plan` (no deps) first, then `prep-image`, then `create-beads`, then `worker` (fan-out parent), then `finish` (fan-in point).

For children under a fan-out parent: bead groups in creation order. Within a bead group, chain follows `blocked_by` ordering.

**Live growth**: When the executor expands a fan-out or the assessor creates new units, a `units_added` PubSub event fires. New units animate into the tree. Parent progress counters update (e.g., "0/5" → "0/7").

**Status bubbling**: Parent nodes show aggregate progress ("3/5 done"). Color: blue if any child running, red if any failed and all terminal, green if all completed.

**Interactions**:
- Click any unit → agent detail panel (chat history, status, correction input).
- Retry failed unit button.
- Stop pipeline with confirmation modal.
- Checkpoint approval when a unit has `requires_approval`.
- Collapse/expand parent groupings.

---

## 6. Recovery and Error Handling

### Missing Tool Recovery

When an agent fails with `{"error": "missing_tool", "tool": "...", "context": "..."}`:

1. Mark the unit as failed.
2. Append the tool to `requirements.txt`.
3. Create an **image-rebuild unit** in the tree (visible to the user).
4. Create a **retry unit** (clone of the failed agent) blocked by the image-rebuild unit.
5. The image-rebuild unit runs. On success, the retry unit becomes ready.
6. On image-rebuild failure, retry up to **3 times** before the pipeline fails.

This applies to any unit — sequential or fan-out children. A missing tool in one bead chain triggers a rebuild that benefits all subsequent units.

### Failed Bead Chains

Failed chains don't block siblings. If `bead-3-worker` fails, beads 1, 2, 4, 5 continue. The fan-out parent waits for all children to reach terminal status.

### Fan-In with Failure

If any child of the fan-out parent has failed when the parent reaches terminal state, the node after fan-in enters **requires approval** with reason: "check and address failure." The user must review, optionally retry failed units, then approve to continue (or stop the pipeline).

### Manual Retry

Users can retry a failed unit from the UI. This resets it to pending, clears its error, and the scheduling loop picks it up on the next pass.

### Pipeline-Level Failure

The pipeline is `failed` when no units are ready, no agents are active, and at least one unit is failed with no recovery path (image rebuild exhausted 3 retries, or user has not approved past a failure checkpoint).

---

## 7. Persistence

| Path | Contents |
|------|----------|
| `.i-love-you-3000/dag.json` | Static DAG template (nodes, edges, parallel groups) |
| `.i-love-you-3000/agents/{name}.json` | Agent configurations (prompt, model, tools) |
| `.i-love-you-3000/runs/{run_id}/work_tree.json` | Full `%{id => WorkUnit}` map, saved after every state change |
| `.i-love-you-3000/runs/{run_id}/outputs/{unit-id}.json` | One file per completed unit |
| `.i-love-you-3000/runs/{run_id}/metadata.json` | Template source, commit SHA, started_at |
| `.beads/issues.jsonl` | Written by `create-beads` agent via `bd` CLI; read by executor for fan-out expansion |

`BeadsWatcher` and `BeadsCoordinator` are not in the execution path. The executor reads `create-beads` output directly for fan-out expansion.

---

## 8. What Exists vs. What Needs Implementation

### Already implemented (structural pieces):

- WorkUnit struct with `parent`, `blocked_by`, `new/1`, `ready?/2`, `start/2`, `complete/2`, `fail/2`, `reset_for_retry/1`, `parent_complete?/2`, `children/2`, `to_map/1`, `from_map/1`
- WorkOutput struct
- WorkTree module (`ready_units/1`, `completed_parents/1`, `root_complete?/1`, `leaf_outputs/1`, `stats/1`)
- WorkTree.Persistence (`save/3`, `load/2`)
- Events module (tree-based events including `units_added`)
- PipelineExecutor with greedy scheduling loop, missing-tool detection, image rebuild
- Pipeline Progress tree rendering with collapse/expand, status colors, parent progress
- Pipeline detail, list, and starter views using WorkTree.Persistence
- Bead to/from WorkUnit conversion
- PipelineRegistry, persistent executor, async mount, PubSub

### Not yet implemented:

- **Fan-out expansion**: Executor ignores `fan_out`/`fan_in` edge flags. No code to transform a node into a parent grouping with per-bead children.
- **Assembly-line child chains**: No code to replicate nodes between fan-out and fan-in boundaries per bead.
- **Max concurrency per fan-out group**: Scheduling loop doesn't cap children of a specific parent.
- **Assessor agent**: No code to detect follow-up requests in output, spawn assessor, or add assessor-created children.
- **Context passing layers**: `build_context_prompt` doesn't distinguish sequential vs. fan-out-child vs. fan-in contexts. No bead-specific data injection.
- **Fan-in with failure → requires approval**: No checkpoint gating on partial failure.
- **Image rebuild as tree unit**: Rebuild is an async Task, not a visible unit in the tree.
- **UI ordering**: Alphabetical sort instead of topological (execution order).
- **UI live growth**: `units_added` event defined but never emitted or handled.
