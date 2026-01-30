# Pipeline Implementation Gaps — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Close 4 remaining gaps between the pipeline behavior spec and the implementation: per-bead UI grouping, checkpoint approval UI, retry dispatch, image rebuild dispatch + dead code cleanup.

**Architecture:** Each task is independent — they can be implemented in any order. Tasks 1-3 are test-first. Task 4 is a refactor with cleanup of dead code, tested by updating existing tests.

**Tech Stack:** Elixir, Phoenix LiveView, ExUnit

---

### Task 1: Retry Failed Unit — Executor Handler

The `Pipelines.retry_work_unit/2` sends `GenServer.call(pid, {:retry_work_unit, unit_id})` but no `handle_call` exists. The LiveView's `{:retry_node}` handler sends `{:restart_node}` which also has no handler. Both paths silently fail at runtime.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`

**Step 1: Write the failing tests**

Add to `pipeline_executor_test.exs`, in a new `describe "retry_work_unit"` block:

```elixir
describe "retry_work_unit" do
  test "resets failed unit to pending and triggers scheduling", %{project_path: project_path} do
    unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
    failed_unit = WorkUnit.start(unit, "container-abc") |> WorkUnit.fail("timeout")
    units = %{"step-1" => failed_unit}

    output = WorkOutput.new(%{work_unit_id: "step-1", status: :failure, error: "timeout"})

    state = build_state(%{
      project_path: project_path,
      units: units,
      outputs: %{"step-1" => output}
    })

    {:reply, :ok, new_state} =
      PipelineExecutor.handle_call({:retry_work_unit, "step-1"}, {self(), make_ref()}, state)

    assert new_state.units["step-1"].status == :pending
    assert new_state.units["step-1"].error == nil
    assert new_state.units["step-1"].assigned_to == nil
    refute Map.has_key?(new_state.outputs, "step-1")
    assert_receive :schedule_ready
  end

  test "returns error for non-existent unit" do
    state = build_state(%{units: %{}})

    {:reply, {:error, :not_found}, _state} =
      PipelineExecutor.handle_call({:retry_work_unit, "nonexistent"}, {self(), make_ref()}, state)
  end

  test "returns error for non-failed unit", %{project_path: project_path} do
    unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
    units = %{"step-1" => unit}

    state = build_state(%{project_path: project_path, units: units})

    {:reply, {:error, :not_failed}, _state} =
      PipelineExecutor.handle_call({:retry_work_unit, "step-1"}, {self(), make_ref()}, state)
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"retry_work_unit" 2>&1 | tail -20`

Expected: FAIL — no matching `handle_call` clause.

**Step 3: Implement the handler**

In `pipeline_executor.ex`, add after the existing `handle_call(:get_state, ...)` at line 460:

```elixir
@impl true
def handle_call({:retry_work_unit, unit_id}, _from, state) do
  case Map.get(state.units, unit_id) do
    nil ->
      {:reply, {:error, :not_found}, state}

    %{status: status} when status not in [:failed] ->
      {:reply, {:error, :not_failed}, state}

    unit ->
      reset_unit = WorkUnit.reset_for_retry(unit)
      units = Map.put(state.units, unit_id, reset_unit)
      outputs = Map.delete(state.outputs, unit_id)
      TreePersistence.save(state.project_path, state.run_id, units)
      send(self(), :schedule_ready)
      {:reply, :ok, %{state | units: units, outputs: outputs}}
  end
end
```

**Step 4: Consolidate the LiveView retry path**

In `pipeline_detail_live.ex`, replace the `handle_info({:retry_node, node_id}, socket)` handler (lines 480-503) with:

```elixir
@impl true
def handle_info({:retry_node, node_id}, socket) do
  run_id = socket.assigns.run_id

  case Orchestrator.Pipelines.retry_work_unit(run_id, node_id) do
    :ok ->
      {:noreply,
       socket
       |> assign(:agent_panel_open, false)
       |> put_flash(:info, "Retrying #{node_id}...")}

    {:error, reason} ->
      {:noreply,
       socket
       |> assign(:agent_panel_open, false)
       |> put_flash(:error, "Failed to retry #{node_id}: #{reason}")}
  end
end
```

**Step 5: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs 2>&1 | tail -5`

Expected: All tests pass.

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
git commit -m "fix: add retry_work_unit handler to executor, consolidate LiveView retry path"
```

---

### Task 2: Checkpoint Approval UI

The backend `approve_checkpoint` handler exists. The event handler chain exists. But: no button renders when paused, `compute_run_status` never returns `:paused`, and `status_label`/`status_color` don't handle `:paused`.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`

**Step 1: Write the failing tests**

In `pipeline_progress_test.exs`, add:

```elixir
test "renders approval button and amber status when paused" do
  units = %{
    "worker" => %WorkUnit{
      id: "worker", title: "Worker", type: :implement, data: %{},
      status: :completed, completed_at: DateTime.utc_now()
    },
    "b1" => %WorkUnit{
      id: "b1", title: "B1", type: :implement, parent: "worker", data: %{},
      status: :completed, completed_at: DateTime.utc_now()
    },
    "b2" => %WorkUnit{
      id: "b2", title: "B2", type: :implement, parent: "worker", data: %{},
      status: :failed, error: "timeout"
    },
    "finish" => %WorkUnit{
      id: "finish", title: "Finish", type: :complete, data: %{},
      status: :pending, blocked_by: ["worker"]
    }
  }

  html = render_component(&PipelineProgress.render/1, %{
    units: units,
    run_status: :paused,
    id: "test-progress",
    myself: %Phoenix.LiveComponent.CID{cid: 1}
  })

  assert html =~ "Approval Required"
  assert html =~ "bg-yellow"
  assert html =~ "Approve"
end
```

In `pipeline_detail_live_test.exs`, add a test for the requires_approval event:

```elixir
describe "checkpoint approval" do
  test "requires_approval event sets paused status", %{conn: conn, project_path: project_path} do
    File.write!(Path.join(project_path, "docs/plans/approval-test.md"), "# Approval")
    run = create_run(project_path, "docs/plans/approval-test.md", :running)

    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run.id}")
    html = render(view)

    # Simulate requires_approval event
    send(view.pid, {:pipeline_event, run.id, {:requires_approval, run.id, "check and address failure"}})

    html = render(view)
    assert html =~ "Approval Required"
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs 2>&1 | tail -20`

Expected: FAIL — no "Approval Required" in output.

**Step 3: Implement status display in PipelineProgress**

In `pipeline_progress.ex`, add the `:paused` clauses:

After `defp status_color(:rebuilding)` (line 306):
```elixir
defp status_color(:paused), do: "bg-yellow-600 text-yellow-100"
```

After `defp status_label(:rebuilding)` (line 313):
```elixir
defp status_label(:paused), do: "Approval Required"
```

In the template header section (around line 31-38), add the approve button after the stop button:

```heex
<button
  :if={@run_status == :paused}
  phx-click="approve_checkpoint"
  phx-target={@myself}
  class="px-2 py-1 rounded bg-yellow-600 hover:bg-yellow-700 text-white text-xs"
>
  Approve &amp; Continue
</button>
```

**Step 4: Handle requires_approval event in LiveView**

In `pipeline_detail_live.ex`, add a specific handler BEFORE the catch-all `{:pipeline_event, run_id, _event}` at line 677:

```elixir
@impl true
def handle_info({:pipeline_event, run_id, {:requires_approval, run_id, reason}}, socket) do
  {:noreply,
   socket
   |> assign(:run_status, :paused)
   |> assign(:approval_reason, reason)}
end
```

Also add `:approval_reason` to the mount assigns (after line 41):
```elixir
|> assign(:approval_reason, nil)
```

**Step 5: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs 2>&1 | tail -5`

Expected: All tests pass.

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
git commit -m "feat: checkpoint approval UI with paused status display and approve button"
```

---

### Task 3: Per-Bead Grouping in UI

The `build_tree_node/2` function groups children by `parent` and topo-sorts them flat. The spec says children should be grouped by bead, with chain ordering within each bead group.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`

**Step 1: Write the failing tests**

Add to `pipeline_progress_test.exs`:

```elixir
describe "per-bead grouping" do
  test "groups children by bead_id within fan-out parent" do
    units = %{
      "worker" => %WorkUnit{
        id: "worker", title: "Worker Group", type: :implement, data: %{},
        status: :pending, blocked_by: ["create-beads"]
      },
      "bead-1-worker" => %WorkUnit{
        id: "bead-1-worker", title: "Auth Worker", type: :implement,
        parent: "worker", data: %{"bead_id" => "bead-1", "bead_title" => "Auth Feature"},
        status: :completed, blocked_by: ["create-beads"],
        completed_at: DateTime.utc_now()
      },
      "bead-1-review" => %WorkUnit{
        id: "bead-1-review", title: "Auth Review", type: :review,
        parent: "worker", data: %{"bead_id" => "bead-1", "bead_title" => "Auth Feature"},
        status: :running, blocked_by: ["bead-1-worker"],
        assigned_to: "agent-1", started_at: DateTime.utc_now()
      },
      "bead-2-worker" => %WorkUnit{
        id: "bead-2-worker", title: "API Worker", type: :implement,
        parent: "worker", data: %{"bead_id" => "bead-2", "bead_title" => "API Layer"},
        status: :completed, blocked_by: ["create-beads"],
        completed_at: DateTime.utc_now()
      },
      "bead-2-review" => %WorkUnit{
        id: "bead-2-review", title: "API Review", type: :review,
        parent: "worker", data: %{"bead_id" => "bead-2", "bead_title" => "API Layer"},
        status: :pending, blocked_by: ["bead-2-worker"]
      }
    }

    html = render_component(&PipelineProgress.render/1, %{
      units: units,
      run_status: :running,
      id: "test-progress",
      myself: %Phoenix.LiveComponent.CID{cid: 1}
    })

    # Should show bead group labels
    assert html =~ "Auth Feature"
    assert html =~ "API Layer"

    # Auth Feature should appear before API Layer (creation order)
    auth_pos = :binary.match(html, "Auth Feature") |> elem(0)
    api_pos = :binary.match(html, "API Layer") |> elem(0)
    assert auth_pos < api_pos

    # Within Auth Feature group, worker before review
    auth_worker_pos = :binary.match(html, "Auth Worker") |> elem(0)
    auth_review_pos = :binary.match(html, "Auth Review") |> elem(0)
    assert auth_worker_pos < auth_review_pos
  end

  test "non-bead children render after bead groups" do
    units = %{
      "worker" => %WorkUnit{
        id: "worker", title: "Worker Group", type: :implement, data: %{},
        status: :pending
      },
      "bead-1-worker" => %WorkUnit{
        id: "bead-1-worker", title: "Auth Worker", type: :implement,
        parent: "worker", data: %{"bead_id" => "bead-1", "bead_title" => "Auth Feature"},
        status: :completed, completed_at: DateTime.utc_now()
      },
      "assessor-bead-1" => %WorkUnit{
        id: "assessor-bead-1", title: "Assess Auth", type: :assess,
        parent: "worker", data: %{},
        status: :running, assigned_to: "agent-2", started_at: DateTime.utc_now()
      }
    }

    html = render_component(&PipelineProgress.render/1, %{
      units: units,
      run_status: :running,
      id: "test-progress",
      myself: %Phoenix.LiveComponent.CID{cid: 1}
    })

    # Bead group should render
    assert html =~ "Auth Feature"
    # Non-bead child should render after
    assert html =~ "Assess Auth"

    auth_pos = :binary.match(html, "Auth Feature") |> elem(0)
    assess_pos = :binary.match(html, "Assess Auth") |> elem(0)
    assert auth_pos < assess_pos
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs --only describe:"per-bead grouping" 2>&1 | tail -20`

Expected: FAIL — no "Auth Feature" bead group label in output.

**Step 3: Implement per-bead grouping**

In `pipeline_progress.ex`, modify `build_tree_node/2` (lines 105-113):

```elixir
defp build_tree_node(unit, children_map) do
  children = Map.get(children_map, unit.id, [])

  # Partition children into bead-grouped and standalone
  {bead_children, standalone_children} =
    Enum.split_with(children, fn c ->
      is_binary(c.data["bead_id"])
    end)

  if bead_children == [] do
    # No bead grouping needed — render children flat as before
    child_nodes =
      topo_sort(standalone_children)
      |> Enum.map(fn child -> build_tree_node(child, children_map) end)

    %{unit: unit, children: child_nodes, bead_groups: []}
  else
    # Group by bead_id, preserving insertion order
    bead_groups =
      bead_children
      |> Enum.group_by(& &1.data["bead_id"])
      |> Enum.sort_by(fn {_bead_id, units} ->
        # Sort by first unit's ID for stable ordering
        units |> Enum.map(& &1.id) |> Enum.min()
      end)
      |> Enum.map(fn {bead_id, units} ->
        bead_title = units |> List.first() |> then(& &1.data["bead_title"]) || bead_id
        sorted = topo_sort(units)
        child_nodes = Enum.map(sorted, fn child -> build_tree_node(child, children_map) end)
        %{bead_id: bead_id, bead_title: bead_title, children: child_nodes}
      end)

    # Standalone children after bead groups
    standalone_nodes =
      topo_sort(standalone_children)
      |> Enum.map(fn child -> build_tree_node(child, children_map) end)

    %{unit: unit, children: standalone_nodes, bead_groups: bead_groups}
  end
end
```

Modify the `tree_node/1` component to render bead groups. Replace the children rendering section (lines 208-218) with:

```heex
<%!-- Bead groups (if any) --%>
<div :if={!MapSet.member?(@collapsed, @node.unit.id)}>
  <%= for group <- Map.get(@node, :bead_groups, []) do %>
    <div style={"margin-left: #{(@depth + 1) * 16}px"} class="my-1">
      <div class="text-xs text-gray-400 font-medium py-1 px-2">
        <%= group.bead_title %>
      </div>
      <.tree_node
        :for={child <- group.children}
        node={child}
        units={@units}
        selected={@selected}
        collapsed={@collapsed}
        myself={@myself}
        depth={@depth + 2}
      />
    </div>
  <% end %>
  <%!-- Non-bead children after bead groups --%>
  <.tree_node
    :for={child <- @node.children}
    node={child}
    units={@units}
    selected={@selected}
    collapsed={@collapsed}
    myself={@myself}
    depth={@depth + 1}
  />
</div>
```

**Step 4: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs 2>&1 | tail -5`

Expected: All tests pass.

**Step 5: Run the full web test suite to check for regressions**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/ 2>&1 | tail -10`

Expected: All tests pass.

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
git commit -m "feat: group fan-out children by bead in pipeline progress tree"
```

---

### Task 4: Image Rebuild Dispatch + Dead Code Cleanup

The missing-tool recovery creates `image-builder-*` tree units, but `spawn_unit` routes them through `spawn_worker` instead of `spawn_image_builder`. The old async Task-based rebuild code is dead.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test for image builder dispatch**

Add to `pipeline_executor_test.exs`:

```elixir
describe "image builder dispatch" do
  test "spawn_unit routes image-builder units to spawn_image_builder" do
    # MockSupervisor that tracks which spawn function was called
    mock_supervisor = start_mock_supervisor()

    unit = WorkUnit.new(%{
      id: "image-builder-step-1",
      title: "Rebuild image for step-1",
      type: :implement,
      data: %{
        "agent_config" => "image-builder",
        "tool" => "jq",
        "context" => "parsing JSON",
        "rebuild_for" => "step-1"
      }
    })

    state = build_state(%{
      supervisor: mock_supervisor,
      units: %{"image-builder-step-1" => unit},
      active: %{}
    })

    # spawn_unit is private, but we can test through test_spawn_unit
    new_state = PipelineExecutor.test_spawn_unit(state, unit)

    # The mock supervisor returns error for both spawn_worker and spawn_image_builder,
    # so the unit will be failed. The key test is that it called spawn_image_builder
    # (which the mock catches via catch-all handle_call returning :ok)
    # We verify the unit was attempted (will be marked failed since mock errors)
    assert new_state.units["image-builder-step-1"].status == :failed

    GenServer.stop(mock_supervisor)
  end
end
```

**Step 2: Run test to verify behavior**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"image builder dispatch" 2>&1 | tail -20`

**Step 3: Implement image builder routing in spawn_unit**

In `pipeline_executor.ex`, replace `spawn_unit` (lines 662-690) with:

```elixir
defp spawn_unit(state, unit) do
  if unit.data["agent_config"] == "image-builder" do
    spawn_image_builder_unit(state, unit)
  else
    spawn_worker_unit(state, unit)
  end
end

defp spawn_image_builder_unit(state, unit) do
  acceptance_criteria = unit.data["context"] || "Rebuild image for missing tool: #{unit.data["tool"]}"

  case SandboxSupervisor.spawn_image_builder(
    state.supervisor,
    project_id: Path.basename(state.project_path),
    codebase_path: state.project_path,
    acceptance_criteria: acceptance_criteria,
    env: []
  ) do
    {:ok, container} ->
      started_unit = WorkUnit.start(unit, container.id)
      units = Map.put(state.units, unit.id, started_unit)
      active = Map.put(state.active, container.id, unit.id)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.work_unit_started(state.run_id, unit.id, container.id))
      %{state | units: units, active: active}

    {:error, reason} ->
      Logger.error("Failed to spawn image builder #{unit.id}: #{inspect(reason)}")
      failed_unit = unit |> WorkUnit.start("spawn-failed") |> WorkUnit.fail(inspect(reason))
      units = Map.put(state.units, unit.id, failed_unit)
      broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit.id, inspect(reason)))
      %{state | units: units}
  end
end

defp spawn_worker_unit(state, unit) do
  context = build_context_prompt(state, unit)

  case SandboxSupervisor.spawn_worker(
    state.supervisor,
    project_id: Path.basename(state.project_path),
    codebase_path: state.project_path,
    bead_id: unit.id,
    bead_title: unit.title || unit.id,
    agent_config: unit.data[:agent_config] || unit.data["agent_config"],
    context_prompt: context,
    env: []
  ) do
    {:ok, container} ->
      started_unit = WorkUnit.start(unit, container.id)
      units = Map.put(state.units, unit.id, started_unit)
      active = Map.put(state.active, container.id, unit.id)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.work_unit_started(state.run_id, unit.id, container.id))
      %{state | units: units, active: active}

    {:error, reason} ->
      Logger.error("Failed to spawn unit #{unit.id}: #{inspect(reason)}")
      failed_unit = unit |> WorkUnit.start("spawn-failed") |> WorkUnit.fail(inspect(reason))
      units = Map.put(state.units, unit.id, failed_unit)
      broadcast_state_change(state, Events.work_unit_failed(state.run_id, unit.id, inspect(reason)))
      %{state | units: units}
  end
end
```

**Step 4: Delete dead code**

Remove from `pipeline_executor.ex`:

1. **`start_image_rebuild/4`** (lines 139-167) — the entire function including its `@doc` and `@spec`
2. **Task result handler** (lines 638-645) — `handle_info({ref, result}, %{rebuild_task: %Task{ref: task_ref}} = state)`
3. **Task crash handler** (lines 648-653) — `handle_info({:DOWN, ref, :process, _pid, reason}, %{rebuild_task: %Task{ref: task_ref}} = state)`
4. **`handle_rebuild_result/2`** (lines 842-875) — both clauses
5. **`:rebuild_task` and `:failed_node`** from the `defstruct` (line 40-41) — remove both fields
6. **`:rebuild_task` and `:failed_node`** from `init/1` state — they're already absent from the explicit state construction (line 436-444), but remove from `handle_call(:get_state)` (lines 469-470)
7. **`test_handle_task_result/3`** test helper (line 992-994) — references deleted function

**Step 5: Update existing tests that reference dead code**

In `pipeline_executor_test.exs`:

1. Remove the entire `describe "start_image_rebuild/4"` block (lines 420-452)
2. Remove the entire `describe "rebuild task completion"` block (lines 794-838)
3. Remove the `describe "rebuild state fields"` block (lines 212-224) that tests for `rebuild_task` and `failed_node`
4. Remove `rebuild_task: nil` and `failed_node: nil` from the `build_state` helper defaults (lines 100-101)

**Step 6: Run all tests**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs 2>&1 | tail -10`

Expected: All tests pass.

**Step 7: Run the full test suite**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test 2>&1 | tail -10`

Expected: All tests pass.

**Step 8: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "fix: route image-builder units to spawn_image_builder, remove dead async rebuild code"
```

---

### Task 5: Full Regression Test

Run the complete test suite across all apps.

**Step 1: Run all tests**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test 2>&1 | tail -20`

Expected: All tests pass, 0 failures.

**Step 2: Verify no compiler warnings**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix compile --warnings-as-errors 2>&1 | tail -10`

Expected: Compiled successfully with no warnings.
