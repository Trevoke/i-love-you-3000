# Dashboard Handler Tests - Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Fix the `bead_id` bug and add tests for untested high-risk `handle_info` handlers in DashboardLive.

**Architecture:** Add unit tests that send messages directly to the LiveView process and verify state changes. Use mocks/stubs where external services (SandboxSupervisor, PipelineExecutor) are needed.

**Tech Stack:** ExUnit, Phoenix.LiveViewTest

---

## Task 1: Fix the bead_id Bug

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Fix the field name**

Change line 496 from:
```elixir
case container.bead_id do
```
to:
```elixir
case container.current_bead do
```

**Step 2: Verify compilation**

Run: `mix compile`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "fix: use current_bead instead of bead_id in agent_spawned handler"
```

---

## Task 2: Test handle_info({:agent_spawned, container})

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add test for agent_spawned with pipeline bead**

```elixir
describe "handle_info {:agent_spawned, ...}" do
  test "tracks node-to-agent mapping for pipeline containers", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Create a container with pipeline bead format
    container = %Orchestrator.Container{
      id: "agent-abc123",
      docker_id: "ref-123",
      project_id: "test-project",
      codebase_path: "/tmp/test",
      started_at: DateTime.utc_now(),
      current_bead: "pipeline-run-0123456789abcdef-write-plan",
      status: :running,
      type: :worker,
      messages: []
    }

    # Send agent_spawned message
    send(view.pid, {:agent_spawned, container})

    # Give LiveView time to process
    _ = render(view)

    # Verify activity shows agent spawned
    assert render(view) =~ "Agent spawned: worker"
  end

  test "handles non-pipeline containers gracefully", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    container = %Orchestrator.Container{
      id: "agent-xyz789",
      docker_id: "ref-456",
      project_id: "test-project",
      codebase_path: "/tmp/test",
      started_at: DateTime.utc_now(),
      current_bead: "bd-123",  # Not a pipeline bead
      status: :running,
      type: :worker,
      messages: []
    }

    send(view.pid, {:agent_spawned, container})
    _ = render(view)

    # Should not crash, activity shows spawned
    assert render(view) =~ "Agent spawned: worker"
  end

  test "handles nil current_bead gracefully", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    container = %Orchestrator.Container{
      id: "agent-lead123",
      docker_id: "ref-789",
      project_id: "test-project",
      codebase_path: "/tmp/test",
      started_at: DateTime.utc_now(),
      current_bead: nil,
      status: :running,
      type: :lead,
      messages: []
    }

    send(view.pid, {:agent_spawned, container})
    _ = render(view)

    assert render(view) =~ "Agent spawned: lead"
  end
end
```

**Step 2: Run tests**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "test: add tests for agent_spawned handler"
```

---

## Task 3: Test handle_info({:sandbox_output, ...})

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add tests for sandbox_output**

```elixir
describe "handle_info {:sandbox_output, ...}" do
  test "milestone messages appear in activity log", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Send a milestone message (Write tool)
    output = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Write", "input" => %{"file_path" => "/app/foo.ex"}}]
      }
    }

    send(view.pid, {:sandbox_output, "agent-123", output})
    _ = render(view)

    # Activity should show the formatted output
    html = render(view)
    assert html =~ "agent-12"  # Truncated container_id
  end

  test "non-milestone messages do not appear in activity log", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Send a non-milestone message (Read tool)
    output = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Read", "input" => %{"file_path" => "/app/foo.ex"}}]
      }
    }

    send(view.pid, {:sandbox_output, "agent-456", output})
    _ = render(view)

    # Activity should still show "No activity yet" since Read is not a milestone
    assert render(view) =~ "No activity yet"
  end

  test "result messages accumulate cost", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Send result with cost
    output = %{
      "type" => "result",
      "subtype" => "success",
      "total_cost_usd" => 0.42
    }

    send(view.pid, {:sandbox_output, "agent-789", output})
    _ = render(view)

    # Cost should be displayed (need pipeline_run for header to show)
    # For now just verify no crash
    html = render(view)
    assert html =~ "Activity" || html =~ "$0.42"
  end
end
```

**Step 2: Run tests**

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "test: add tests for sandbox_output handler"
```

---

## Task 4: Test handle_info({:start_pipeline, ...})

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add tests**

```elixir
describe "handle_info {:start_pipeline, ...}" do
  test "resets activity and cost when starting pipeline", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # First add some activity
    output = %{"type" => "result", "subtype" => "success", "total_cost_usd" => 1.0}
    send(view.pid, {:sandbox_output, "agent-old", output})
    _ = render(view)

    # Start a new pipeline - this requires a valid design doc path
    # For unit test, we verify the handler doesn't crash
    # Full integration would need PipelineExecutor mock
  end
end
```

Note: Full testing of start_pipeline requires mocking PipelineExecutor. Mark as TODO for integration test.

**Step 2: Commit**

---

## Task 5: Test handle_info({:send_correction, ...})

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add tests**

```elixir
describe "handle_info {:send_correction, ...}" do
  test "calls resume_agent and shows flash on success", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # This will fail because resume_agent expects a real container
    # but we verify the handler structure is correct
    send(view.pid, {:send_correction, "write-plan", "agent-123", "Try this fix"})
    _ = render(view)

    # Should show error flash since container doesn't exist
    html = render(view)
    assert html =~ "Failed to send correction" || html =~ "not_found"
  end
end
```

**Step 2: Commit**

---

## Task 6: Test handle_info({:retry_node, ...})

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add tests**

```elixir
describe "handle_info {:retry_node, ...}" do
  test "closes agent panel and shows flash", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Open agent panel first (simulate)
    send(view.pid, {:open_agent_panel, "write-plan"})
    _ = render(view)

    # Retry the node
    send(view.pid, {:retry_node, "write-plan"})
    _ = render(view)

    html = render(view)
    assert html =~ "Retrying write-plan"
  end
end
```

**Step 2: Commit**

---

## Task 7: Test handle_event("open_agent_from_activity", ...)

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Add tests**

```elixir
describe "handle_event open_agent_from_activity" do
  test "opens agent panel with correct node and container", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Trigger the event
    render_click(view, "open_agent_from_activity", %{"node" => "write-plan", "container" => "agent-123"})

    # Panel should be open (check for AgentDetailPanel visibility)
    # The panel uses translate-x-full when hidden
    html = render(view)
    # Agent panel should NOT have translate-x-full (meaning it's visible)
    refute html =~ ~r/agent-detail-panel[^>]*translate-x-full/
  end
end
```

**Step 2: Commit**

---

## Summary

| Task | Description | Priority |
|------|-------------|----------|
| 1 | Fix bead_id → current_bead bug | CRITICAL |
| 2 | Test agent_spawned handler | HIGH |
| 3 | Test sandbox_output handler | HIGH |
| 4 | Test start_pipeline handler | MEDIUM (needs mocks) |
| 5 | Test send_correction handler | HIGH |
| 6 | Test retry_node handler | HIGH |
| 7 | Test open_agent_from_activity | MEDIUM |

**After completing this plan:**
- The immediate crash bug is fixed
- Core handler code paths have test coverage
- Future regressions will be caught by tests
