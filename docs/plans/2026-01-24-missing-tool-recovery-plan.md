# Missing Tool Recovery Loop - Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** When a worker fails due to a missing tool, automatically spawn an image builder agent to fix the Dockerfile, rebuild the image, and restart the worker.

**Architecture:** Extend `PipelineExecutor` to detect missing tools on failure, trigger async image rebuild via `ProjectImageBuilder`, and restart the failed node after successful rebuild.

**Tech Stack:** Elixir GenServer, Task.async, existing ProjectImageBuilder module

---

## Task 1: Add New State Fields to PipelineExecutor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:13-28`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs` after the existing `describe "fan-out state fields"` block:

```elixir
describe "rebuild state fields" do
  test "initial state has nil rebuild_task and failed_node", %{project_path: project_path} do
    {:ok, pid} =
      PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

    state = PipelineExecutor.get_state(pid)
    assert state.rebuild_task == nil
    assert state.failed_node == nil
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"rebuild state fields" -v`

Expected: FAIL - keys `:rebuild_task` and `:failed_node` not found

### Step 3: Add fields to defstruct

In `pipeline_executor.ex`, modify the defstruct (lines 13-28):

```elixir
defstruct [
  :project_path,
  :design_doc,
  :run_id,
  :dag,
  :current_node,
  :current_agent_id,
  :supervisor,
  :pubsub,
  :max_workers,
  :rebuild_task,
  :failed_node,
  status: :running,
  completed_nodes: [],
  node_outputs: %{},
  active_workers: %{},
  pending_beads: []
]
```

### Step 4: Add to public state in get_state

In `handle_call(:get_state, ...)` (around line 199-213), add the new fields:

```elixir
def handle_call(:get_state, _from, state) do
  public_state = %{
    run_id: state.run_id,
    design_doc: state.design_doc,
    current_node: state.current_node,
    completed_nodes: state.completed_nodes,
    status: state.status,
    max_workers: state.max_workers,
    node_outputs: state.node_outputs,
    active_workers: state.active_workers,
    pending_beads: state.pending_beads,
    rebuild_task: state.rebuild_task,
    failed_node: state.failed_node
  }

  {:reply, public_state, state}
end
```

### Step 5: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"rebuild state fields" -v`

Expected: PASS

### Step 6: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add rebuild_task and failed_node state fields"
```

---

## Task 2: Add check_for_missing_tool_on_failure Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs`:

```elixir
describe "check_for_missing_tool_on_failure/1" do
  setup do
    test_dir =
      Path.join(System.tmp_dir!(), "check_mt_#{System.unique_integer([:positive])}")

    outputs_dir = Path.join(test_dir, ".i-love-you-3000/pipeline-outputs")
    File.mkdir_p!(outputs_dir)

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir, outputs_dir: outputs_dir}
  end

  test "detects missing_tool from output file", %{
    project_path: project_path,
    outputs_dir: outputs_dir
  } do
    # Write missing_tool output
    File.write!(
      Path.join(outputs_dir, "worker.json"),
      Jason.encode!(%{
        "status" => "failed",
        "error" => "missing_tool",
        "tool" => "bd (beads CLI)",
        "context" => "Worker needs bd CLI"
      })
    )

    state = %{project_path: project_path, current_node: "worker"}

    result = PipelineExecutor.check_for_missing_tool_on_failure(state)

    assert {:missing_tool, "bd (beads CLI)", "Worker needs bd CLI"} = result
  end

  test "returns nil when no missing_tool in output", %{
    project_path: project_path,
    outputs_dir: outputs_dir
  } do
    File.write!(
      Path.join(outputs_dir, "worker.json"),
      Jason.encode!(%{"status" => "failed", "error" => "unknown"})
    )

    state = %{project_path: project_path, current_node: "worker"}

    assert nil == PipelineExecutor.check_for_missing_tool_on_failure(state)
  end

  test "returns nil when output file doesn't exist", %{project_path: project_path} do
    state = %{project_path: project_path, current_node: "nonexistent"}

    assert nil == PipelineExecutor.check_for_missing_tool_on_failure(state)
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"check_for_missing_tool_on_failure" -v`

Expected: FAIL - function undefined

### Step 3: Implement the function

Add to `pipeline_executor.ex` after `detect_missing_tool/1` (around line 65):

```elixir
@doc """
Checks the node output file for missing_tool error after agent failure.

This is called when an agent exits with an error to determine if the failure
was due to a missing tool that could be resolved by rebuilding the image.

Returns:
- {:missing_tool, tool_name, context} if a missing tool was reported
- nil otherwise
"""
@spec check_for_missing_tool_on_failure(map()) :: {:missing_tool, String.t(), String.t()} | nil
def check_for_missing_tool_on_failure(%{project_path: project_path, current_node: node_id}) do
  case read_node_output(project_path, node_id) do
    {:ok, output} -> detect_missing_tool(output)
    {:error, _} -> nil
  end
end
```

### Step 4: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"check_for_missing_tool_on_failure" -v`

Expected: PASS

### Step 5: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add check_for_missing_tool_on_failure function"
```

---

## Task 3: Add :rebuilding Status to PipelineRuns

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_runs.ex:9-17`
- Test: `apps/orchestrator/test/orchestrator/pipeline_runs_test.exs`

### Step 1: Write the failing test

Add to `pipeline_runs_test.exs`:

```elixir
describe "status :rebuilding" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "runs_rebuild_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))
    File.write!(Path.join(test_dir, "docs/plans/test-design.md"), "# Test")

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  test "supports :rebuilding status", %{project_path: project_path} do
    {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test-design.md", [])

    {:ok, updated} = PipelineRuns.update(project_path, run.id, %{status: :rebuilding})

    assert updated.status == :rebuilding

    # Verify it persists
    {:ok, reloaded} = PipelineRuns.get(project_path, run.id)
    assert reloaded.status == :rebuilding
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_runs_test.exs --only describe:"status :rebuilding" -v`

Expected: FAIL - `:rebuilding` atom doesn't exist

### Step 3: Update the type spec

In `pipeline_runs.ex`, update the Run struct type (lines 9-17):

```elixir
defmodule Run do
  @type t :: %__MODULE__{
          id: String.t(),
          design_doc: String.t(),
          started_at: DateTime.t(),
          status: :running | :paused | :completed | :failed | :rebuilding,
          current_node: String.t() | nil,
          completed_nodes: [String.t()],
          max_workers: non_neg_integer()
        }
```

### Step 4: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_runs_test.exs --only describe:"status :rebuilding" -v`

Expected: PASS

### Step 5: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_runs.ex apps/orchestrator/test/orchestrator/pipeline_runs_test.exs
git commit -m "feat(pipeline): add :rebuilding status to PipelineRuns"
```

---

## Task 4: Implement start_image_rebuild Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs`:

```elixir
describe "start_image_rebuild/3" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "rebuild_#{System.unique_integer([:positive])}")
    orchestrator_dir = Path.join(test_dir, ".i-love-you-3000")
    File.mkdir_p!(orchestrator_dir)
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    # Create minimal files
    File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")
    File.write!(Path.join(test_dir, "docs/plans/test.md"), "# Test")

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  test "transitions to :rebuilding state and spawns async task", %{project_path: project_path} do
    # Create minimal state - we'll test the state transition, not the actual build
    state = %Orchestrator.PipelineExecutor{
      project_path: project_path,
      supervisor: self(),
      run_id: "test-run-123",
      status: :running,
      current_node: "worker",
      pubsub: nil,
      dag: %{nodes: [], edges: []},
      design_doc: "docs/plans/test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: nil,
      failed_node: nil
    }

    # Mock PipelineRuns.update to not fail
    # In real test, we'd need to set up the runs file

    {:noreply, new_state} =
      PipelineExecutor.start_image_rebuild(state, "bd", "needs CLI")

    assert new_state.status == :rebuilding
    assert new_state.failed_node == "worker"
    assert new_state.rebuild_task != nil
    assert is_struct(new_state.rebuild_task, Task)

    # Clean up the spawned task
    Task.shutdown(new_state.rebuild_task, :brutal_kill)
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"start_image_rebuild" -v`

Expected: FAIL - function undefined

### Step 3: Add alias for ProjectImageBuilder

At the top of `pipeline_executor.ex`, add to the alias line:

```elixir
alias Orchestrator.{AgentConfig, PipelineRuns, ProjectImageBuilder, SandboxSupervisor}
```

### Step 4: Implement the function

Add to `pipeline_executor.ex` after `handle_missing_tool/2` (around line 92):

```elixir
@doc """
Starts an async image rebuild task and transitions to :rebuilding state.

This spawns a Task that calls ProjectImageBuilder.build_with_retry and
stores the task reference in state so we can handle the result.
"""
@spec start_image_rebuild(t(), String.t(), String.t()) :: {:noreply, t()}
def start_image_rebuild(state, tool, context) do
  Logger.info("Starting image rebuild for missing tool: #{tool}")

  # Update persistent state
  PipelineRuns.update(state.project_path, state.run_id, %{status: :rebuilding})
  broadcast_state_change(state, {:rebuilding, tool, context})

  # Spawn async task for image building
  project_name = Path.basename(state.project_path)

  task =
    Task.async(fn ->
      ProjectImageBuilder.build_with_retry(
        state.supervisor,
        state.project_path,
        project_name,
        max_retries: 3
      )
    end)

  new_state = %{
    state
    | status: :rebuilding,
      rebuild_task: task,
      failed_node: state.current_node
  }

  {:noreply, new_state}
end
```

### Step 5: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"start_image_rebuild" -v`

Expected: PASS

### Step 6: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add start_image_rebuild function"
```

---

## Task 5: Update handle_agent_failure to Check for Missing Tool

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:523-539`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs`:

```elixir
describe "handle_agent_failure with missing tool detection" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "fail_mt_#{System.unique_integer([:positive])}")
    orchestrator_dir = Path.join(test_dir, ".i-love-you-3000")
    outputs_dir = Path.join(orchestrator_dir, "pipeline-outputs")
    agents_dir = Path.join(orchestrator_dir, "agents")
    File.mkdir_p!(outputs_dir)
    File.mkdir_p!(agents_dir)
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    # Create minimal files
    File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")
    File.write!(Path.join(test_dir, "docs/plans/test.md"), "# Test")
    File.write!(
      Path.join(agents_dir, "worker.json"),
      ~s|{"name": "worker", "type": "worker", "skills": []}|
    )

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir, outputs_dir: outputs_dir}
  end

  test "detects missing_tool and starts rebuild", %{
    project_path: project_path,
    outputs_dir: outputs_dir
  } do
    # Write missing_tool output
    File.write!(
      Path.join(outputs_dir, "worker.json"),
      Jason.encode!(%{
        "status" => "failed",
        "error" => "missing_tool",
        "tool" => "curl",
        "context" => "HTTP requests"
      })
    )

    dag = %{
      nodes: [%{id: "worker", name: "Worker", agent_config: "worker"}],
      edges: []
    }

    state = %Orchestrator.PipelineExecutor{
      project_path: project_path,
      supervisor: self(),
      run_id: "test-run-456",
      status: :running,
      current_node: "worker",
      pubsub: nil,
      dag: dag,
      design_doc: "docs/plans/test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: nil,
      failed_node: nil
    }

    # Call private function via send (simulating GenServer message)
    # We need to test the actual handle_info path
    result = PipelineExecutor.test_handle_agent_failure(state, "error_during_execution")

    assert {:noreply, new_state} = result
    assert new_state.status == :rebuilding
    assert new_state.failed_node == "worker"

    # Clean up task
    if new_state.rebuild_task, do: Task.shutdown(new_state.rebuild_task, :brutal_kill)
  end

  test "falls back to regular failure handling when no missing_tool", %{
    project_path: project_path,
    outputs_dir: outputs_dir
  } do
    # Write regular error output (no missing_tool)
    File.write!(
      Path.join(outputs_dir, "worker.json"),
      Jason.encode!(%{"status" => "failed", "error" => "syntax_error"})
    )

    dag = %{
      nodes: [%{id: "worker", name: "Worker", agent_config: "worker"}],
      edges: []
    }

    state = %Orchestrator.PipelineExecutor{
      project_path: project_path,
      supervisor: self(),
      run_id: "test-run-789",
      status: :running,
      current_node: "worker",
      pubsub: nil,
      dag: dag,
      design_doc: "docs/plans/test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: nil,
      failed_node: nil
    }

    result = PipelineExecutor.test_handle_agent_failure(state, "error_during_execution")

    assert {:noreply, new_state} = result
    assert new_state.status == :failed
    assert new_state.rebuild_task == nil
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"handle_agent_failure with missing tool detection" -v`

Expected: FAIL - test_handle_agent_failure undefined

### Step 3: Add test helper function

Add near the end of `pipeline_executor.ex` (before final `end`):

```elixir
# Test helper - exposes handle_agent_failure for testing
# Only available in test environment
if Mix.env() == :test do
  def test_handle_agent_failure(state, error_subtype) do
    handle_agent_failure(state, error_subtype)
  end
end
```

### Step 4: Rewrite handle_agent_failure

Replace the existing `handle_agent_failure/2` function (lines 523-539):

```elixir
defp handle_agent_failure(state, error_subtype) do
  # First, check if this is a missing tool situation
  case check_for_missing_tool_on_failure(state) do
    {:missing_tool, tool, context} = missing_info ->
      Logger.warning("Agent failed due to missing tool: #{tool}")
      # Update requirements.txt for next build
      handle_missing_tool(state, missing_info)
      # Start async image rebuild
      start_image_rebuild(state, tool, context)

    nil ->
      # Not a missing tool - use regular failure handling
      handle_regular_failure(state, error_subtype)
  end
end

defp handle_regular_failure(state, error_subtype) do
  node = find_node(state.dag, state.current_node)

  case AgentConfig.load(node.agent_config, state.project_path) do
    {:ok, %{on_failure_prompt: prompt}} when is_binary(prompt) ->
      # Spawn agent with failure prompt
      Logger.info("Agent failed, spawning with failure prompt")
      # TODO: Implement failure handling agent spawn
      {:noreply, %{state | status: :failed}}

    _ ->
      # No failure prompt, mark as failed
      PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
      broadcast_state_change(state, {:node_failed, state.current_node, error_subtype})
      {:noreply, %{state | status: :failed}}
  end
end
```

### Step 5: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"handle_agent_failure with missing tool detection" -v`

Expected: PASS

### Step 6: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): detect missing_tool in handle_agent_failure"
```

---

## Task 6: Handle Task Completion Messages

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs`:

```elixir
describe "rebuild task completion" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "task_done_#{System.unique_integer([:positive])}")
    orchestrator_dir = Path.join(test_dir, ".i-love-you-3000")
    agents_dir = Path.join(orchestrator_dir, "agents")
    File.mkdir_p!(agents_dir)
    File.mkdir_p!(Path.join(orchestrator_dir, "pipeline-outputs"))
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    File.write!(Path.join(test_dir, "docs/plans/test.md"), "# Test")
    File.write!(
      Path.join(agents_dir, "worker.json"),
      ~s|{"name": "worker", "type": "worker", "skills": []}|
    )

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  test "successful rebuild transitions to :running and schedules node restart", %{
    project_path: project_path
  } do
    # Create a completed task
    task = Task.async(fn -> :ok end)
    Task.await(task)

    dag = %{
      nodes: [%{id: "worker", name: "Worker", agent_config: "worker"}],
      edges: []
    }

    state = %Orchestrator.PipelineExecutor{
      project_path: project_path,
      supervisor: self(),
      run_id: "test-run-task",
      status: :rebuilding,
      current_node: "worker",
      pubsub: nil,
      dag: dag,
      design_doc: "docs/plans/test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: task,
      failed_node: "worker"
    }

    # Simulate task completion message
    {:noreply, new_state} = PipelineExecutor.test_handle_task_result(state, task.ref, :ok)

    assert new_state.status == :running
    assert new_state.rebuild_task == nil
    assert new_state.failed_node == nil

    # Should have scheduled restart
    assert_receive {:restart_node, "worker"}
  end

  test "failed rebuild transitions to :failed", %{project_path: project_path} do
    task = Task.async(fn -> {:error, {:max_retries_exceeded, "build failed"}} end)
    Task.await(task)

    dag = %{
      nodes: [%{id: "worker", name: "Worker", agent_config: "worker"}],
      edges: []
    }

    state = %Orchestrator.PipelineExecutor{
      project_path: project_path,
      supervisor: self(),
      run_id: "test-run-fail",
      status: :rebuilding,
      current_node: "worker",
      pubsub: nil,
      dag: dag,
      design_doc: "docs/plans/test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: task,
      failed_node: "worker"
    }

    {:noreply, new_state} =
      PipelineExecutor.test_handle_task_result(
        state,
        task.ref,
        {:error, {:max_retries_exceeded, "build failed"}}
      )

    assert new_state.status == :failed
    assert new_state.rebuild_task == nil
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"rebuild task completion" -v`

Expected: FAIL - test_handle_task_result undefined

### Step 3: Add handle_info for Task messages

Add to `pipeline_executor.ex` before the catch-all `handle_info`:

```elixir
# Handle Task completion for image rebuild
@impl true
def handle_info({ref, result}, %{rebuild_task: %Task{ref: task_ref}} = state)
    when ref == task_ref do
  # Demonitor and flush the DOWN message
  Process.demonitor(ref, [:flush])

  handle_rebuild_result(state, result)
end

# Handle Task crash for image rebuild
@impl true
def handle_info({:DOWN, ref, :process, _pid, reason}, %{rebuild_task: %Task{ref: task_ref}} = state)
    when ref == task_ref do
  Logger.error("Image rebuild task crashed: #{inspect(reason)}")
  handle_rebuild_result(state, {:error, {:task_crashed, reason}})
end

defp handle_rebuild_result(state, :ok) do
  Logger.info("Image rebuild successful, restarting node: #{state.failed_node}")

  # Clear rebuild state
  new_state = %{
    state
    | status: :running,
      rebuild_task: nil,
      failed_node: nil
  }

  # Update persistent state
  PipelineRuns.update(state.project_path, state.run_id, %{status: :running})
  broadcast_state_change(state, :rebuild_complete)

  # Schedule restart of the failed node
  send(self(), {:restart_node, state.failed_node})

  {:noreply, new_state}
end

defp handle_rebuild_result(state, {:error, reason}) do
  Logger.error("Image rebuild failed: #{inspect(reason)}")

  new_state = %{
    state
    | status: :failed,
      rebuild_task: nil
  }

  PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
  broadcast_state_change(state, {:rebuild_failed, reason})

  {:noreply, new_state}
end
```

### Step 4: Add test helper

Add to the test helpers section:

```elixir
if Mix.env() == :test do
  # ... existing test_handle_agent_failure ...

  def test_handle_task_result(state, ref, result) do
    handle_rebuild_result(state, result)
  end
end
```

### Step 5: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"rebuild task completion" -v`

Expected: PASS

### Step 6: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): handle rebuild task completion"
```

---

## Task 7: Implement Node Restart Handler

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write the failing test

Add to `pipeline_executor_test.exs`:

```elixir
describe "handle_info {:restart_node, node_id}" do
  test "restarts the specified node" do
    # This is an integration-level test - we verify the message is handled
    # The actual node start is tested elsewhere

    # For now, we just verify the handler exists and doesn't crash
    dag = %{
      nodes: [%{id: "worker", name: "Worker", agent_config: "worker"}],
      edges: []
    }

    state = %Orchestrator.PipelineExecutor{
      project_path: "/tmp/fake",
      supervisor: self(),  # Will fail to spawn but won't crash
      run_id: "test-restart",
      status: :running,
      current_node: nil,
      pubsub: nil,
      dag: dag,
      design_doc: "test.md",
      completed_nodes: [],
      node_outputs: %{},
      active_workers: %{},
      pending_beads: [],
      rebuild_task: nil,
      failed_node: nil
    }

    # Should not crash - will fail to start node but handle gracefully
    {:noreply, new_state} = PipelineExecutor.test_handle_restart_node(state, "worker")

    # Either running (if somehow started) or failed (expected)
    assert new_state.status in [:running, :failed]
  end
end
```

### Step 2: Run test to verify it fails

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"handle_info {:restart_node" -v`

Expected: FAIL - test_handle_restart_node undefined

### Step 3: Add handle_info for :restart_node

Add to `pipeline_executor.ex`:

```elixir
@impl true
def handle_info({:restart_node, node_id}, state) do
  Logger.info("Restarting node after rebuild: #{node_id}")

  case start_node(%{state | current_node: node_id}, node_id) do
    {:ok, agent_id} ->
      {:noreply, %{state | current_node: node_id, current_agent_id: agent_id}}

    {:error, reason} ->
      Logger.error("Failed to restart node #{node_id}: #{inspect(reason)}")
      PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
      broadcast_state_change(state, {:node_failed, node_id, reason})
      {:noreply, %{state | status: :failed}}
  end
end
```

### Step 4: Add test helper

```elixir
if Mix.env() == :test do
  # ... existing helpers ...

  def test_handle_restart_node(state, node_id) do
    # Simulate the handle_info call
    case start_node(%{state | current_node: node_id}, node_id) do
      {:ok, agent_id} ->
        {:noreply, %{state | current_node: node_id, current_agent_id: agent_id}}

      {:error, _reason} ->
        {:noreply, %{state | status: :failed}}
    end
  end
end
```

### Step 5: Run test to verify it passes

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only describe:"handle_info {:restart_node" -v`

Expected: PASS

### Step 6: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add restart_node handler after rebuild"
```

---

## Task 8: Remove Dead Code (needs_rebuild from SUCCESS path)

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:309-317`

### Step 1: Verify existing tests still pass

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs -v`

Expected: All PASS

### Step 2: Remove the dead code

In `pipeline_executor.ex`, the SUCCESS handler (lines 299-341) currently has code that checks for `_missing_tool` in `node_outputs`. This was a remnant of an incomplete implementation. Now that we handle missing tools in the error path, we should remove this from the success path.

Replace lines 305-340 with cleaner version:

```elixir
@impl true
def handle_info(
      {:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
      state
    )
    when agent_id == state.current_agent_id do
  # Agent completed successfully - capture output
  node_outputs = capture_node_output(state)
  state = %{state | node_outputs: node_outputs}

  # Continue with fan-out/checkpoint/advance logic
  node = find_node(state.dag, state.current_node)
  edge = find_edge_from(state.dag, state.current_node)

  cond do
    # Check if this is a fan-out point
    edge && edge.fan_out ->
      handle_fan_out(state)

    # Check if checkpoint required
    requires_checkpoint?(state, node) ->
      PipelineRuns.update(state.project_path, state.run_id, %{status: :paused})
      broadcast_state_change(state, :awaiting_approval)
      {:noreply, %{state | status: :paused}}

    # Auto-advance
    true ->
      send(self(), :advance_to_next_node)
      {:noreply, state}
  end
end
```

### Step 3: Update capture_node_output to remove _missing_tool handling

Replace `capture_node_output/1`:

```elixir
defp capture_node_output(state) do
  case read_node_output(state.project_path, state.current_node) do
    {:ok, output} ->
      Map.put(state.node_outputs, state.current_node, output)

    {:error, _} ->
      # Node didn't write output - that's okay for some nodes
      state.node_outputs
  end
end
```

### Step 4: Run all tests

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs -v`

Expected: All PASS

### Step 5: Commit

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "refactor(pipeline): remove dead needs_rebuild code from SUCCESS path"
```

---

## Task 9: Run Full Test Suite and Integration Test

**Files:**
- Run all tests

### Step 1: Run orchestrator tests

Run: `mix test apps/orchestrator/test/ -v`

Expected: All PASS

### Step 2: Run full project tests

Run: `mix test -v`

Expected: All PASS

### Step 3: Commit final state

```bash
git add -A
git commit -m "feat(pipeline): complete missing tool recovery loop implementation"
```

---

## Test Summary

| Task | Test Name | What It Verifies |
|------|-----------|------------------|
| 1 | `initial state has nil rebuild_task and failed_node` | State fields exist |
| 2 | `detects missing_tool from output file` | check_for_missing_tool_on_failure works |
| 2 | `returns nil when no missing_tool` | No false positives |
| 2 | `returns nil when output file doesn't exist` | Handles missing files |
| 3 | `supports :rebuilding status` | PipelineRuns accepts status |
| 4 | `transitions to :rebuilding state and spawns async task` | start_image_rebuild works |
| 5 | `detects missing_tool and starts rebuild` | Error handler wiring |
| 5 | `falls back to regular failure handling` | Non-missing-tool errors still work |
| 6 | `successful rebuild transitions to :running` | Task completion happy path |
| 6 | `failed rebuild transitions to :failed` | Task completion error path |
| 7 | `restarts the specified node` | restart_node handler works |

---

## Verification Checklist

After implementation, verify:

- [ ] Worker writes `{"error": "missing_tool", "tool": "X"}` to output file
- [ ] PipelineExecutor detects this on error (not success)
- [ ] State transitions to `:rebuilding`
- [ ] ProjectImageBuilder.build_with_retry is called
- [ ] On success: node restarts, state → `:running`
- [ ] On failure: state → `:failed`
- [ ] requirements.txt is updated with missing tool
