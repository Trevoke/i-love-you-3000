# Missing Tool Recovery Loop - Design

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** When a worker fails due to a missing tool, automatically spawn an image builder agent to fix the Dockerfile, rebuild the image, and restart the worker.

**Architecture:** Extend `PipelineExecutor` to detect missing tools on failure (not just success), trigger `ProjectImageBuilder.build_with_retry`, and restart the failed node after successful rebuild. Replace dead-end `:needs_rebuild` with active `:rebuilding` state.

**Tech Stack:** Elixir GenServer, existing ProjectImageBuilder module, existing SandboxSupervisor

---

## Root Causes Being Fixed

1. Missing tool detection only runs on SUCCESS result (should also run on ERROR)
2. Error handler doesn't read output file to check for missing_tool
3. `:needs_rebuild` status is a dead end with no handler
4. Return value of `handle_missing_tool` is ignored
5. No code wires detection to `ProjectImageBuilder.build_with_retry`
6. PubSub message `{:missing_tool, ...}` has no subscriber

## Design Overview

### State Machine Changes

**Current states:** `:running`, `:paused`, `:completed`, `:failed`, `:needs_rebuild` (dead end)

**New states:** `:running`, `:rebuilding`, `:paused`, `:completed`, `:failed`

- Remove `:needs_rebuild` (dead end)
- Add `:rebuilding` (active state during image rebuild)

### Flow

```
Worker exits with error
        ↓
handle_agent_failure reads output file
        ↓
detect_missing_tool finds missing tool?
    YES → transition to :rebuilding
          spawn ProjectImageBuilder.build_with_retry (async Task)
    NO  → existing failure handling (check on_failure_prompt, etc.)
        ↓
Image build completes
    SUCCESS → restart failed node, transition to :running
    FAILURE → transition to :failed
```

---

## Task 1: Add Missing Tool Check to Error Handler

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:523-539`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write failing test - error handler reads output file

```elixir
# In pipeline_executor_test.exs

describe "handle_agent_failure with missing tool" do
  setup do
    project_path = Path.join(System.tmp_dir!(), "test_project_#{:rand.uniform(100000)}")
    File.mkdir_p!(Path.join(project_path, ".i-love-you-3000/pipeline-outputs"))
    on_exit(fn -> File.rm_rf!(project_path) end)
    %{project_path: project_path}
  end

  test "detects missing_tool from output file and returns :rebuilding", %{project_path: project_path} do
    # Write missing_tool output file
    output_path = Path.join(project_path, ".i-love-you-3000/pipeline-outputs/worker.json")
    File.write!(output_path, Jason.encode!(%{
      "status" => "failed",
      "error" => "missing_tool",
      "tool" => "bd (beads CLI)",
      "context" => "Worker needs bd CLI"
    }))

    state = %{
      project_path: project_path,
      current_node: "worker",
      status: :running,
      run_id: "test-run",
      # ... other required state fields
    }

    # This should detect missing_tool and return :rebuilding status
    # (actual implementation will be async, but state transition is testable)
    result = PipelineExecutor.check_for_missing_tool_on_failure(state)

    assert {:missing_tool, "bd (beads CLI)", "Worker needs bd CLI"} = result
  end

  test "returns nil when no missing_tool in output", %{project_path: project_path} do
    output_path = Path.join(project_path, ".i-love-you-3000/pipeline-outputs/worker.json")
    File.write!(output_path, Jason.encode!(%{"status" => "failed", "error" => "unknown"}))

    state = %{project_path: project_path, current_node: "worker"}

    assert nil == PipelineExecutor.check_for_missing_tool_on_failure(state)
  end

  test "returns nil when output file doesn't exist", %{project_path: project_path} do
    state = %{project_path: project_path, current_node: "nonexistent"}

    assert nil == PipelineExecutor.check_for_missing_tool_on_failure(state)
  end
end
```

### Step 2: Implement `check_for_missing_tool_on_failure/1`

```elixir
# In pipeline_executor.ex

@doc """
Checks the node output file for missing_tool error after agent failure.
Returns {:missing_tool, tool, context} or nil.
"""
@spec check_for_missing_tool_on_failure(map()) :: {:missing_tool, String.t(), String.t()} | nil
def check_for_missing_tool_on_failure(state) do
  case read_node_output(state.project_path, state.current_node) do
    {:ok, output} -> detect_missing_tool(output)
    {:error, _} -> nil
  end
end
```

### Step 3: Update `handle_agent_failure/2` to check for missing tool

```elixir
defp handle_agent_failure(state, error_subtype) do
  # First, check if this is a missing tool situation
  case check_for_missing_tool_on_failure(state) do
    {:missing_tool, tool, context} = missing_info ->
      Logger.warning("Agent failed due to missing tool: #{tool}")
      handle_missing_tool(state, missing_info)
      start_image_rebuild(state, tool, context)

    nil ->
      # Original behavior - check for failure prompt
      handle_regular_failure(state, error_subtype)
  end
end

defp handle_regular_failure(state, error_subtype) do
  node = find_node(state.dag, state.current_node)

  case AgentConfig.load(node.agent_config, state.project_path) do
    {:ok, %{on_failure_prompt: prompt}} when is_binary(prompt) ->
      Logger.info("Agent failed, spawning with failure prompt")
      # TODO: Implement failure handling agent spawn
      {:noreply, %{state | status: :failed}}

    _ ->
      PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
      broadcast_state_change(state, {:node_failed, state.current_node, error_subtype})
      {:noreply, %{state | status: :failed}}
  end
end
```

---

## Task 2: Implement Async Image Rebuild

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write failing test - rebuild transitions to :rebuilding state

```elixir
describe "start_image_rebuild/3" do
  test "transitions to :rebuilding state and spawns async task" do
    # Setup with mock supervisor
    state = %{
      project_path: "/tmp/test",
      supervisor: self(),  # Will receive messages
      run_id: "test-run",
      status: :running,
      current_node: "worker",
      pubsub: nil
    }

    {:noreply, new_state} = PipelineExecutor.start_image_rebuild(state, "bd", "needs CLI")

    assert new_state.status == :rebuilding
    assert new_state.rebuild_task != nil
  end
end
```

### Step 2: Implement `start_image_rebuild/3`

```elixir
@doc """
Starts an async image rebuild task and transitions to :rebuilding state.
"""
def start_image_rebuild(state, tool, context) do
  Logger.info("Starting image rebuild for missing tool: #{tool}")

  # Update persistent state
  PipelineRuns.update(state.project_path, state.run_id, %{status: :rebuilding})
  broadcast_state_change(state, {:rebuilding, tool, context})

  # Spawn async task for image building
  project_name = Path.basename(state.project_path)

  task = Task.async(fn ->
    ProjectImageBuilder.build_with_retry(
      state.supervisor,
      state.project_path,
      project_name,
      max_retries: 3
    )
  end)

  {:noreply, %{state | status: :rebuilding, rebuild_task: task, failed_node: state.current_node}}
end
```

### Step 3: Add rebuild_task and failed_node to state struct

In the state initialization, add:
```elixir
rebuild_task: nil,
failed_node: nil
```

---

## Task 3: Handle Rebuild Completion

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

### Step 1: Write failing test - successful rebuild restarts node

```elixir
describe "handle_info for Task completion" do
  test "successful rebuild restarts the failed node" do
    state = %{
      status: :rebuilding,
      failed_node: "worker",
      rebuild_task: %Task{ref: make_ref()},
      # ... other state
    }

    # Simulate task completion message
    task_ref = state.rebuild_task.ref
    msg = {task_ref, :ok}

    {:noreply, new_state} = PipelineExecutor.handle_info(msg, state)

    assert new_state.status == :running
    assert new_state.rebuild_task == nil
    assert new_state.current_node == "worker"  # Restarted
  end

  test "failed rebuild transitions to :failed" do
    state = %{
      status: :rebuilding,
      failed_node: "worker",
      rebuild_task: %Task{ref: make_ref()},
      run_id: "test-run",
      project_path: "/tmp/test",
      pubsub: nil
    }

    task_ref = state.rebuild_task.ref
    msg = {task_ref, {:error, {:max_retries_exceeded, "build failed"}}}

    {:noreply, new_state} = PipelineExecutor.handle_info(msg, state)

    assert new_state.status == :failed
  end
end
```

### Step 2: Implement handle_info for Task completion

```elixir
@impl true
def handle_info({ref, result}, %{rebuild_task: %Task{ref: ref}} = state) do
  # Flush the DOWN message
  Process.demonitor(ref, [:flush])

  handle_rebuild_result(state, result)
end

@impl true
def handle_info({:DOWN, ref, :process, _pid, reason}, %{rebuild_task: %Task{ref: ref}} = state) do
  # Task crashed
  Logger.error("Image rebuild task crashed: #{inspect(reason)}")
  handle_rebuild_result(state, {:error, {:task_crashed, reason}})
end

defp handle_rebuild_result(state, :ok) do
  Logger.info("Image rebuild successful, restarting node: #{state.failed_node}")

  # Clear rebuild state
  new_state = %{state |
    status: :running,
    rebuild_task: nil,
    failed_node: nil
  }

  # Update persistent state
  PipelineRuns.update(state.project_path, state.run_id, %{status: :running})
  broadcast_state_change(state, :rebuild_complete)

  # Restart the failed node
  send(self(), {:restart_node, state.failed_node})

  {:noreply, new_state}
end

defp handle_rebuild_result(state, {:error, reason}) do
  Logger.error("Image rebuild failed: #{inspect(reason)}")

  new_state = %{state |
    status: :failed,
    rebuild_task: nil
  }

  PipelineRuns.update(state.project_path, state.run_id, %{status: :failed})
  broadcast_state_change(state, {:rebuild_failed, reason})

  {:noreply, new_state}
end
```

### Step 3: Implement handle_info for :restart_node

```elixir
@impl true
def handle_info({:restart_node, node_id}, state) do
  Logger.info("Restarting node after rebuild: #{node_id}")

  # Use existing start_node logic
  case start_node(%{state | current_node: node_id}, node_id) do
    {:ok, agent_id} ->
      {:noreply, %{state | current_node: node_id, current_agent_id: agent_id}}
    {:error, reason} ->
      Logger.error("Failed to restart node #{node_id}: #{inspect(reason)}")
      {:noreply, %{state | status: :failed}}
  end
end
```

---

## Task 4: Update PipelineRuns Status Enum

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_runs.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_runs_test.exs`

### Step 1: Write failing test

```elixir
test "supports :rebuilding status" do
  {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test.md", [])

  {:ok, updated} = PipelineRuns.update(project_path, run.id, %{status: :rebuilding})

  assert updated.status == :rebuilding
end
```

### Step 2: Update type spec and atom handling

```elixir
# In Run struct
@type t :: %__MODULE__{
  ...
  status: :running | :paused | :completed | :failed | :rebuilding,
  ...
}
```

---

## Task 5: Remove Dead Code

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

### Changes

1. Remove the `:needs_rebuild` handling from SUCCESS path (lines 310-317) - it's now in error path
2. Remove unused `:needs_rebuild` state references
3. The `handle_missing_tool` function stays - it writes to requirements.txt which is still useful

---

## Task 6: Integration Test

**Files:**
- Create: `apps/orchestrator/test/orchestrator/missing_tool_recovery_integration_test.exs`

```elixir
defmodule Orchestrator.MissingToolRecoveryIntegrationTest do
  @moduledoc """
  Integration test for the missing tool recovery loop.

  Tests the full flow:
  1. Worker writes missing_tool output
  2. PipelineExecutor detects it on failure
  3. Triggers image rebuild
  4. Restarts worker after rebuild
  """
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 120_000

  alias Orchestrator.{PipelineExecutor, PipelineRuns, SandboxSupervisor}

  setup do
    project_path = Path.join(System.tmp_dir!(), "recovery_test_#{:rand.uniform(100000)}")
    setup_test_project(project_path)

    on_exit(fn -> File.rm_rf!(project_path) end)

    %{project_path: project_path}
  end

  test "full recovery loop: missing tool → rebuild → restart", %{project_path: project_path} do
    # This test requires Docker - skip if not available
    unless docker_available?() do
      IO.puts("Skipping integration test - Docker not available")
      :ok
    else
      # Start supervisor
      {:ok, supervisor} = SandboxSupervisor.start_link(project_path: project_path)

      # Create a pipeline run with a simple DAG
      dag = %{
        nodes: [%{id: "test-node", agent_config: "test-agent.yaml"}],
        edges: []
      }

      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test.md", [])

      # Write missing_tool output before starting
      # (In real scenario, worker writes this)
      write_missing_tool_output(project_path, "test-node", "curl", "Need curl for HTTP")

      # Start pipeline executor
      {:ok, executor} = PipelineExecutor.start_link(
        project_path: project_path,
        run_id: run.id,
        dag: dag,
        supervisor: supervisor
      )

      # Wait for recovery to complete (with timeout)
      assert_receive {:pipeline_event, _, :rebuild_complete}, 60_000

      # Verify final state
      {:ok, final_run} = PipelineRuns.get(project_path, run.id)
      assert final_run.status in [:running, :completed]
    end
  end

  defp setup_test_project(path) do
    File.mkdir_p!(Path.join(path, ".i-love-you-3000/pipeline-outputs"))
    File.mkdir_p!(Path.join(path, "docs/plans"))

    # Write minimal Dockerfile
    File.write!(
      Path.join(path, ".i-love-you-3000/Dockerfile"),
      "FROM orchestrator-agent\n"
    )
  end

  defp write_missing_tool_output(project_path, node_id, tool, context) do
    output_path = Path.join(project_path, ".i-love-you-3000/pipeline-outputs/#{node_id}.json")
    File.write!(output_path, Jason.encode!(%{
      "status" => "failed",
      "error" => "missing_tool",
      "tool" => tool,
      "context" => context
    }))
  end

  defp docker_available? do
    case System.cmd("docker", ["info"], stderr_to_stdout: true) do
      {_, 0} -> true
      _ -> false
    end
  rescue
    _ -> false
  end
end
```

---

## Test Summary

| Test File | Test Name | What It Verifies |
|-----------|-----------|------------------|
| `pipeline_executor_test.exs` | `detects missing_tool from output file` | Error handler reads output file |
| `pipeline_executor_test.exs` | `returns nil when no missing_tool` | Doesn't false positive |
| `pipeline_executor_test.exs` | `returns nil when output file doesn't exist` | Handles missing files |
| `pipeline_executor_test.exs` | `transitions to :rebuilding state` | State machine works |
| `pipeline_executor_test.exs` | `successful rebuild restarts node` | Happy path completion |
| `pipeline_executor_test.exs` | `failed rebuild transitions to :failed` | Error handling |
| `pipeline_runs_test.exs` | `supports :rebuilding status` | Persistence layer updated |
| `missing_tool_recovery_integration_test.exs` | `full recovery loop` | End-to-end flow |

---

## Commit Plan

1. **Test infrastructure** - Add test helpers and fixtures
2. **check_for_missing_tool_on_failure** - New function with tests
3. **handle_agent_failure update** - Wire missing tool check
4. **start_image_rebuild** - Async rebuild with state transition
5. **handle_rebuild_result** - Task completion handlers
6. **Integration test** - Full loop verification
7. **Cleanup** - Remove dead `:needs_rebuild` code
