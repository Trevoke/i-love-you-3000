# UI Behavior Tests Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Fix broken phx-change handlers and add comprehensive user behavior tests for all LiveView components.

**Architecture:** TDD approach - write failing test first, then fix the handler. Each component gets its own test file with tests for every user interaction (typing, clicking, submitting).

**Tech Stack:** Phoenix LiveView 1.1, ExUnit, Phoenix.LiveViewTest

---

## Phase 1: Fix Broken Handlers

### Task 1.1: Fix ChatPanel update_input handler

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex:19`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/components/chat_panel_test.exs`

**Step 1: Write the failing test**

Add to existing test file:

```elixir
test "update_input updates input assign when typing" do
  html =
    render_component(ChatPanel,
      id: "chat-panel",
      project_name: "test-project"
    )

  # Simulate typing - the input has name="message"
  # This will fail because handler expects %{"value" => ...}
  assert html =~ ~s(name="message")
end
```

**Step 2: Verify the bug exists**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/chat_panel_test.exs --trace`

The test passes but we know from runtime the handler crashes. The real test is:

```elixir
test "typing in message input updates state" do
  {:ok, view, _html} = live_isolated(build_conn(), ChatPanel, session: %{"id" => "chat-panel", "project_name" => "test"})

  # This crashes with FunctionClauseError
  render_change(view, "update_input", %{"message" => "hello"})
end
```

But live_isolated doesn't work well with live_component. Instead, test through parent:

In `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`, add:

```elixir
describe "chat panel" do
  test "typing in chat input updates state", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Open chat
    view |> element("button", "Chat") |> render_click()

    # Type in chat - this will crash with current code
    view |> element("#chat-input") |> render_change(%{"message" => "hello"})

    # Verify input value updated
    assert render(view) =~ ~s(value="hello")
  end
end
```

**Step 3: Fix the handler**

In `apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex`, change line 19:

From:
```elixir
def handle_event("update_input", %{"value" => value}, socket) do
```

To:
```elixir
def handle_event("update_input", %{"message" => value}, socket) do
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "fix: ChatPanel update_input handler matches form field name"
```

---

## Phase 2: Project Picker Behavior Tests

### Task 2.1: Test project picker form submission

**Files:**
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

```elixir
describe "open project form" do
  @tag :tmp_dir
  test "submitting valid project navigates to dashboard", %{conn: conn, tmp_dir: tmp_dir} do
    # Create a real project directory
    project_path = Path.join(tmp_dir, "my-project")
    File.mkdir_p!(project_path)
    Application.put_env(:orchestrator_web, :projects_base_path, tmp_dir)

    {:ok, view, _html} = live(conn, "/")

    # Type project name
    view |> element("form") |> render_change(%{"project_name" => "my-project"})

    # Submit form
    view |> element("form") |> render_submit()

    # Should navigate to dashboard
    assert_redirect(view, "/projects/my-project")
  end

  test "submitting empty project name does nothing", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    # Submit with empty input
    view |> element("form") |> render_submit()

    # Should stay on same page (no redirect)
    assert render(view) =~ "Orchestrator"
  end

  test "submitting non-existent project shows error", %{conn: conn} do
    Application.put_env(:orchestrator_web, :projects_base_path, "/nonexistent/path")

    {:ok, view, _html} = live(conn, "/")

    view |> element("form") |> render_change(%{"project_name" => "fake-project"})
    view |> element("form") |> render_submit()

    # Should show error flash
    assert render(view) =~ "Directory not found"
  end
end
```

**Step 2: Run test to verify behavior**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --trace`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git commit -m "test: add project picker form submission tests"
```

---

## Phase 3: Dashboard Behavior Tests

### Task 3.1: Test dashboard toggle buttons

**Files:**
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the tests**

```elixir
describe "header buttons" do
  test "clicking Chat button opens chat panel", %{conn: conn} do
    {:ok, view, html} = live(conn, "/projects/test-project")

    # Chat panel not visible initially
    refute html =~ "Chat with Lead"

    # Click Chat button
    view |> element("button", "Chat") |> render_click()

    # Chat panel now visible
    assert render(view) =~ "Chat with Lead"
  end

  test "clicking Chat button again closes chat panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Open chat
    view |> element("button", "Chat") |> render_click()
    assert render(view) =~ "Chat with Lead"

    # Close chat
    view |> element("button", "Chat") |> render_click()
    refute render(view) =~ "Chat with Lead"
  end

  test "clicking Edit Pipeline button opens DAG editor", %{conn: conn} do
    {:ok, view, html} = live(conn, "/projects/test-project")

    # DAG editor not visible initially
    refute html =~ "Edit Pipeline"
    # Wait, the button says "Edit Pipeline" too. Use modal title instead:
    refute html =~ ~s(class="text-xl font-semibold text-gray-100">Edit Pipeline)

    # Click Edit Pipeline button
    view |> element("button", "Edit Pipeline") |> render_click()

    # DAG editor modal now visible (has the close button)
    assert render(view) =~ "Add Skill"
  end
end
```

**Step 2: Run tests**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "test: add dashboard header button tests"
```

---

## Phase 4: Chat Panel Full Behavior Tests

### Task 4.1: Test chat panel interactions

**Files:**
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the tests**

Add to the `describe "chat panel"` block:

```elixir
test "submitting message adds it to chat", %{conn: conn} do
  {:ok, view, _html} = live(conn, "/projects/test-project")

  # Open chat
  view |> element("button", "Chat") |> render_click()

  # Type message
  view |> element("#chat-input") |> render_change(%{"message" => "Hello agent"})

  # Submit form
  view |> element("form[phx-submit=send_message]") |> render_submit()

  # Message appears in chat
  assert render(view) =~ "Hello agent"
end

test "clicking close button closes chat panel", %{conn: conn} do
  {:ok, view, _html} = live(conn, "/projects/test-project")

  # Open chat
  view |> element("button", "Chat") |> render_click()
  assert render(view) =~ "Chat with Lead"

  # Click X button in chat panel
  view |> element("button", "✕") |> render_click()

  # Chat panel closed
  refute render(view) =~ "Chat with Lead"
end

test "empty message submission does nothing", %{conn: conn} do
  {:ok, view, _html} = live(conn, "/projects/test-project")

  # Open chat
  view |> element("button", "Chat") |> render_click()

  # Submit empty form
  view |> element("form[phx-submit=send_message]") |> render_submit()

  # No message added, still shows placeholder
  assert render(view) =~ "Start a conversation"
end
```

**Step 2: Run tests**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "test: add chat panel interaction tests"
```

---

## Phase 5: DAG Editor Behavior Tests

### Task 5.1: Test DAG editor basic interactions

**Files:**
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/components/dag_editor_test.exs`

**Step 1: Write the tests**

```elixir
defmodule OrchestratorWebWeb.Components.DAGEditorTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  @test_project_dir System.tmp_dir!() |> Path.join("dag_editor_test_#{:rand.uniform(100000)}")

  setup do
    File.mkdir_p!(@test_project_dir)
    File.mkdir_p!(Path.join(@test_project_dir, ".orchestrator/skills"))

    # Create empty DAG
    dag_path = Path.join(@test_project_dir, ".orchestrator/dag.json")
    File.write!(dag_path, ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, Path.dirname(@test_project_dir))

    on_exit(fn -> File.rm_rf!(@test_project_dir) end)

    {:ok, project_name: Path.basename(@test_project_dir)}
  end

  describe "DAG editor" do
    test "clicking Add Skill creates a new skill", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()

      # Initially no skills
      assert render(view) =~ "No skills yet"

      # Add a skill
      view |> element("button", "+ Add Skill") |> render_click()

      # New skill appears
      assert render(view) =~ "New Skill"
      refute render(view) =~ "No skills yet"
    end

    test "clicking close button closes DAG editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor
      view |> element("button", "Edit Pipeline") |> render_click()
      assert render(view) =~ "Add Skill"

      # Close it
      view |> element("button", "✕") |> render_click()

      # Modal gone
      refute render(view) =~ "Add Skill"
    end

    test "clicking edit skill opens skill editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor and add a skill
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()

      # Click edit button (✎)
      view |> element("button", "✎") |> render_click()

      # Skill editor opens
      assert render(view) =~ "Edit:"
      assert render(view) =~ "Save"
      assert render(view) =~ "Cancel"
    end

    test "typing in skill editor textarea updates content", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Type in textarea
      view |> element("textarea[name=content]") |> render_change(%{"content" => "# My Skill\n\nDo the thing."})

      # Content updated
      assert render(view) =~ "My Skill"
    end

    test "clicking Save closes skill editor", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Save
      view |> element("button", "Save") |> render_click()

      # Editor closed
      refute render(view) =~ "Edit:"
    end

    test "clicking Cancel closes skill editor without saving", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor, add skill, edit it
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      view |> element("button", "✎") |> render_click()

      # Cancel
      view |> element("button", "Cancel") |> render_click()

      # Editor closed
      refute render(view) =~ "Edit:"
    end

    test "clicking delete removes skill", %{conn: conn, project_name: project_name} do
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Open DAG editor and add a skill
      view |> element("button", "Edit Pipeline") |> render_click()
      view |> element("button", "+ Add Skill") |> render_click()
      assert render(view) =~ "New Skill"

      # Delete it
      view |> element("button", "🗑") |> render_click()

      # Skill gone
      assert render(view) =~ "No skills yet"
    end
  end
end
```

**Step 2: Run tests**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/dag_editor_test.exs --trace`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/components/dag_editor_test.exs
git commit -m "test: add DAG editor behavior tests"
```

---

## Phase 6: Final Verification

### Task 6.1: Run full test suite

**Step 1: Run all tests**

Run: `mix test --trace`
Expected: All tests pass

**Step 2: Verify test count increased**

Should have approximately:
- Project Picker: 5 tests (was 3)
- Dashboard: 8+ tests (was 1)
- Chat Panel: 2 tests
- DAG Editor: 7 tests

Total: ~22+ orchestrator_web tests (was ~4)

**Step 3: Final commit**

```bash
git add -A
git commit -m "test: complete UI behavior test coverage"
```

---

## Summary

| Phase | Tasks | What it covers |
|-------|-------|----------------|
| 1 | 1.1 | Fix ChatPanel broken handler |
| 2 | 2.1 | Project Picker form tests |
| 3 | 3.1 | Dashboard toggle button tests |
| 4 | 4.1 | Chat Panel interaction tests |
| 5 | 5.1 | DAG Editor full behavior tests |
| 6 | 6.1 | Final verification |

**Total: 6 tasks**
