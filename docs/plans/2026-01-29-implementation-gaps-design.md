# Pipeline Implementation Gaps — Focused Fix Design

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Close 4 remaining gaps between the pipeline behavior spec and the implementation.

**Scope:** Per-bead UI grouping, checkpoint approval UI, retry dispatch, image rebuild dispatch + dead code cleanup.

---

## Gap 1: Per-Bead Grouping in UI

**Problem:** `PipelineProgress.build_tree_node/2` collects all children of a fan-out parent and topo-sorts them flat. The spec says: "bead groups in creation order. Within a bead group, chain follows `blocked_by` ordering."

**Fix:**

In `build_tree_node/2`, after collecting children for a fan-out parent, add a secondary grouping step:

1. Partition children into those with `data["bead_id"]` and those without.
2. Group the bead children by `bead_id`.
3. Order bead groups by creation order (the order they appear, or by bead index if available).
4. Within each bead group, topo-sort the chain.
5. Non-bead children (assessor units, image-rebuild units) render after bead groups as standalone items.

The tree node struct gains an optional `bead_groups` field:

```elixir
%{
  unit: parent_unit,
  children: [],           # non-bead children (standalone)
  bead_groups: [          # only present on fan-out parents
    %{bead_id: "bead-1", bead_title: "Auth Feature", children: [tree_nodes]},
    %{bead_id: "bead-2", bead_title: "API Layer", children: [tree_nodes]},
  ]
}
```

In the template, each bead group renders as a subtle container with a label (from `bead_title` in the unit's data) and indented chain units inside. Non-fan-out parents render children the same as today.

**Files:**
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex` — `build_tree_node/2`, `tree_node/1` template

---

## Gap 2: Checkpoint Approval UI

**Problem:** The executor pauses and broadcasts `{:requires_approval, run_id, reason}` when a fan-in detects failed children. The handler chain exists end-to-end (`pipeline_progress.ex` event → LiveView → executor `approve_checkpoint`). But: no button is rendered, `compute_run_status` never returns `:paused`, and `status_label`/`status_color` don't handle it.

**Fix:**

**A. LiveView: Handle the requires_approval event.**

Add a specific `handle_info` clause for `{:pipeline_event, run_id, {:requires_approval, _run_id, reason}}` that sets:
- `run_status: :paused`
- `approval_reason: reason` (new assign)

When the pipeline resumes (any subsequent event like `:work_unit_started`), `compute_run_status` returns `:running` again naturally since units will be running.

**B. PipelineProgress: Status display.**

Add to `status_label/1`: `:paused` → `"Approval Required"`.
Add to `status_color/1`: `:paused` → amber/yellow classes.

**C. PipelineProgress: Approve button.**

In the header, when `@run_status == :paused`, render an "Approve & Continue" button that fires the existing `"approve_checkpoint"` event. Optionally show the reason text ("check and address failure").

**Files:**
- `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex` — new `handle_info` clause, new assign
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex` — `status_label`, `status_color`, template button

---

## Gap 3: Retry Failed Unit

**Problem:** Two retry paths exist, both broken at the executor:
- `handle_info({:retry_node, node_id})` sends `{:restart_node, node_id}` to the executor — no handler exists.
- `handle_event("retry_unit")` calls `Pipelines.retry_work_unit/2` → `GenServer.call(pid, {:retry_work_unit, unit_id})` — no `handle_call` exists.

Both silently fail (or crash) at runtime.

**Fix:**

**A. Add `handle_call({:retry_work_unit, unit_id})` to PipelineExecutor.**

```elixir
def handle_call({:retry_work_unit, unit_id}, _from, state) do
  case Map.get(state.units, unit_id) do
    nil ->
      {:reply, {:error, :not_found}, state}

    %{status: status} when status not in [:failed, :stopped] ->
      {:reply, {:error, :not_failed}, state}

    unit ->
      reset_unit = WorkUnit.reset_for_retry(unit)
      units = Map.put(state.units, unit_id, reset_unit)
      # Remove stale output
      outputs = Map.delete(state.outputs, unit_id)
      TreePersistence.save(state.project_path, state.run_id, units)
      send(self(), :schedule_ready)
      {:reply, :ok, %{state | units: units, outputs: outputs}}
  end
end
```

**B. Consolidate LiveView retry paths.**

Change `handle_info({:retry_node, node_id})` to call `Pipelines.retry_work_unit(run_id, node_id)` instead of sending `{:restart_node, ...}`. Remove the output file deletion (executor handles output cleanup via `Map.delete` on `state.outputs`; the agent overwrites the disk file on re-execution).

Both UI paths (AgentDetailPanel button → `{:retry_node}`, and any direct `"retry_unit"` event) converge on the same `Pipelines.retry_work_unit/2` → executor `handle_call`.

**Files:**
- `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` — new `handle_call` clause
- `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex` — simplify `handle_info({:retry_node, ...})`

---

## Gap 4: Image Rebuild Dispatch + Dead Code Cleanup

**Problem:** The missing-tool recovery creates `image-builder-*` and `retry-*` tree units. But `spawn_unit` routes everything through `SandboxSupervisor.spawn_worker`, which doesn't know how to run an image build. `SandboxSupervisor` has a separate `spawn_image_builder` function. Meanwhile, the old async Task approach (`start_image_rebuild/4`, Task result handlers, `handle_rebuild_result/2`) is dead code.

**Fix:**

**A. Route image-builder units to the correct spawn function.**

In `spawn_unit`, check the unit's `data["agent_config"]`. If it's `"image-builder"`, call `SandboxSupervisor.spawn_image_builder` instead of `spawn_worker`:

```elixir
defp spawn_unit(state, unit) do
  if unit.data["agent_config"] == "image-builder" do
    spawn_image_builder_unit(state, unit)
  else
    spawn_worker_unit(state, unit)
  end
end
```

`spawn_image_builder_unit` calls `SandboxSupervisor.spawn_image_builder` with the acceptance criteria from `unit.data["context"]` or a built prompt. It follows the same completion tracking pattern (add to `state.active`, persist, broadcast).

**B. Delete dead code.**

Remove from `pipeline_executor.ex`:
- `start_image_rebuild/4` function
- `handle_info({ref, result}, ...)` for Task results (the rebuild-specific clause)
- `handle_info({:DOWN, ref, ...}, ...)` for Task crashes (the rebuild-specific clause)
- `handle_rebuild_result/2`
- `rebuild_task` and `failed_node` fields from initial state in `init/1`
- `:rebuilding` status handling if it's only used by the old path

**Files:**
- `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` — `spawn_unit` routing, dead code removal, state cleanup
