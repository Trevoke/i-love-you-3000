# Recent Projects Cleanup Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add edit mode to the recent projects list allowing users to select and delete multiple projects at once.

**Architecture:** Add `remove/1` to RecentProjects module, then extend ProjectPickerLive with edit mode state (`:edit_mode`, `:selected_paths`) and four new events. Template changes add checkboxes and action bar in edit mode.

**Tech Stack:** Elixir, Phoenix LiveView, TailwindCSS

---

## Task 1: Add RecentProjects.remove/1

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web/recent_projects.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs`

**Step 1: Write the failing test**

Add to `recent_projects_test.exs`:

```elixir
describe "remove/1" do
  test "removes specified paths from recent list" do
    RecentProjects.add("/home/user/project1")
    RecentProjects.add("/home/user/project2")
    RecentProjects.add("/home/user/project3")

    RecentProjects.remove(["/home/user/project1", "/home/user/project3"])

    result = RecentProjects.list()
    assert length(result) == 1
    assert hd(result).path == "/home/user/project2"
  end

  test "handles removing non-existent paths gracefully" do
    RecentProjects.add("/home/user/project1")

    RecentProjects.remove(["/home/user/nonexistent"])

    result = RecentProjects.list()
    assert length(result) == 1
  end

  test "handles empty list" do
    RecentProjects.add("/home/user/project1")

    RecentProjects.remove([])

    result = RecentProjects.list()
    assert length(result) == 1
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs --only describe:"remove/1"`

Expected: FAIL with "undefined function remove/1"

**Step 3: Write minimal implementation**

Add to `recent_projects.ex` after the `add/1` function:

```elixir
def remove(paths) when is_list(paths) do
  projects = list()
  paths_set = MapSet.new(paths)

  updated = Enum.reject(projects, &(&1.path in paths_set))

  config_dir = config_dir()
  File.mkdir_p!(config_dir)
  File.write!(recent_file(), Jason.encode!(Enum.map(updated, &to_map/1)))
  :ok
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs`

Expected: All tests pass

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web/recent_projects.ex apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs
git commit -m "feat(recent-projects): add remove/1 to delete multiple projects"
```

---

## Task 2: Add edit mode state to ProjectPickerLive

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

Add to `project_picker_live_test.exs`:

```elixir
describe "edit mode" do
  test "toggle_edit_mode enters edit mode", %{conn: conn} do
    OrchestratorWeb.RecentProjects.add("/home/user/project1")
    {:ok, view, _html} = live(conn, "/")

    # Edit button should be visible
    assert render(view) =~ "✎"

    # Click edit button
    view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

    # Should show Done button and Cancel
    html = render(view)
    assert html =~ "Done"
    assert html =~ "Cancel"
  end

  test "edit mode not visible when list is empty", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/")

    # Edit button should not be visible
    refute html =~ "phx-click=\"toggle_edit_mode\""
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: FAIL (no edit button exists yet)

**Step 3: Write minimal implementation**

In `project_picker_live.ex`, update `mount/3`:

```elixir
def mount(_params, _session, socket) do
  projects = RecentProjects.list()
  home_dir = System.user_home!()

  {:ok,
   socket
   |> assign(:projects, projects)
   |> assign(:project_input, "")
   |> assign(:pending_create, nil)
   |> assign(:browser_open, false)
   |> assign(:browser_path, home_dir)
   |> assign(:browser_entries, [])
   |> assign(:edit_mode, false)
   |> assign(:selected_paths, MapSet.new())}
end
```

Add the event handler:

```elixir
@impl true
def handle_event("toggle_edit_mode", _params, socket) do
  {:noreply,
   socket
   |> assign(:edit_mode, !socket.assigns.edit_mode)
   |> assign(:selected_paths, MapSet.new())}
end
```

Update the panel header in `render/1`. Find this line:

```elixir
<.panel title="Recent Projects">
```

Replace with:

```elixir
<.panel>
  <:title>
    <div class="flex items-center justify-between w-full">
      <span>Recent Projects</span>
      <button
        :if={@projects != [] and not @edit_mode}
        phx-click="toggle_edit_mode"
        class="text-gray-500 hover:text-gray-300 text-sm"
      >
        ✎
      </button>
      <button
        :if={@edit_mode}
        phx-click="toggle_edit_mode"
        class="text-blue-400 hover:text-blue-300 text-sm"
      >
        Done
      </button>
    </div>
  </:title>
```

Also add Cancel button. After the project list div, before `</.panel>`:

```elixir
<div :if={@edit_mode} class="mt-4 pt-4 border-t border-gray-700 flex justify-between items-center">
  <button
    phx-click="toggle_edit_mode"
    class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
  >
    Cancel
  </button>
  <button
    disabled={MapSet.size(@selected_paths) == 0}
    phx-click="delete_selected"
    class={[
      "px-3 py-1.5 text-sm rounded",
      MapSet.size(@selected_paths) == 0 && "bg-gray-700 text-gray-500 cursor-not-allowed",
      MapSet.size(@selected_paths) > 0 && "bg-red-600 hover:bg-red-700 text-white"
    ]}
  >
    Delete Selected ({MapSet.size(@selected_paths)})
  </button>
</div>
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git commit -m "feat(project-picker): add edit mode toggle"
```

---

## Task 3: Add project selection checkboxes

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

Add to the "edit mode" describe block:

```elixir
test "clicking project row in edit mode toggles selection", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Click project to select it
  view |> element("button[phx-click=toggle_project_selection]") |> render_click()

  # Should show 1 selected
  assert render(view) =~ "Delete Selected (1)"

  # Click again to deselect
  view |> element("button[phx-click=toggle_project_selection]") |> render_click()

  # Should show 0 selected
  assert render(view) =~ "Delete Selected (0)"
end

test "selected rows show visual highlight", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Select project
  view |> element("button[phx-click=toggle_project_selection]") |> render_click()

  # Should have selected styling (bg-gray-600 instead of hover:bg-gray-700)
  assert render(view) =~ "bg-gray-600"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: FAIL (no toggle_project_selection event)

**Step 3: Write minimal implementation**

Add event handler:

```elixir
@impl true
def handle_event("toggle_project_selection", %{"path" => path}, socket) do
  selected = socket.assigns.selected_paths

  updated =
    if MapSet.member?(selected, path) do
      MapSet.delete(selected, path)
    else
      MapSet.put(selected, path)
    end

  {:noreply, assign(socket, :selected_paths, updated)}
end
```

Update the project button in `render/1`. Replace the existing project button:

```elixir
<button
  :for={project <- @projects}
  phx-click="select_project"
  phx-value-name={Path.basename(project.path)}
  class="w-full text-left px-4 py-3 rounded-lg hover:bg-gray-700 transition-colors flex justify-between items-center"
>
```

With this conditional version:

```elixir
<button
  :for={project <- @projects}
  phx-click={if @edit_mode, do: "toggle_project_selection", else: "select_project"}
  phx-value-name={Path.basename(project.path)}
  phx-value-path={project.path}
  class={[
    "w-full text-left px-4 py-3 rounded-lg transition-colors flex items-center",
    not @edit_mode && "hover:bg-gray-700",
    @edit_mode && project.path in @selected_paths && "bg-gray-600",
    @edit_mode && project.path not in @selected_paths && "hover:bg-gray-700"
  ]}
>
  <span :if={@edit_mode} class="mr-3">
    <input
      type="checkbox"
      checked={project.path in @selected_paths}
      class="w-4 h-4 rounded bg-gray-700 border-gray-600 text-blue-500 focus:ring-blue-500 focus:ring-offset-gray-800"
      onclick="event.stopPropagation()"
    />
  </span>
  <span class="flex items-center gap-2 flex-1">
    <span class="text-gray-400">📁</span>
    <span class="text-gray-100">{Path.basename(project.path)}</span>
  </span>
  <span class="text-gray-500 text-sm">{format_timestamp(project.timestamp)}</span>
</button>
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git commit -m "feat(project-picker): add project selection checkboxes"
```

---

## Task 4: Add select all checkbox

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

Add to the "edit mode" describe block:

```elixir
test "header checkbox selects all projects", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  OrchestratorWeb.RecentProjects.add("/home/user/project2")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Click select all
  view |> element("input[phx-click=toggle_select_all]") |> render_click()

  # Should show 2 selected
  assert render(view) =~ "Delete Selected (2)"
end

test "header checkbox deselects all when all selected", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Select all
  view |> element("input[phx-click=toggle_select_all]") |> render_click()
  assert render(view) =~ "Delete Selected (1)"

  # Click again to deselect all
  view |> element("input[phx-click=toggle_select_all]") |> render_click()

  # Should show 0 selected
  assert render(view) =~ "Delete Selected (0)"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: FAIL (no toggle_select_all event)

**Step 3: Write minimal implementation**

Add event handler:

```elixir
@impl true
def handle_event("toggle_select_all", _params, socket) do
  projects = socket.assigns.projects
  selected = socket.assigns.selected_paths
  all_paths = MapSet.new(projects, & &1.path)

  updated =
    if MapSet.equal?(selected, all_paths) do
      MapSet.new()
    else
      all_paths
    end

  {:noreply, assign(socket, :selected_paths, updated)}
end
```

Add a helper function:

```elixir
defp select_all_state(projects, selected_paths) do
  all_paths = MapSet.new(projects, & &1.path)
  selected_count = MapSet.size(selected_paths)
  total_count = length(projects)

  cond do
    selected_count == 0 -> :none
    selected_count == total_count -> :all
    true -> :some
  end
end
```

Update the panel title section. After `<span>Recent Projects</span>`, add:

```elixir
<span :if={@edit_mode} class="ml-2 text-sm text-gray-400">
  ({MapSet.size(@selected_paths)} selected)
</span>
```

And add the select-all checkbox. In the panel title div, before "Recent Projects" span:

```elixir
<input
  :if={@edit_mode}
  type="checkbox"
  phx-click="toggle_select_all"
  checked={select_all_state(@projects, @selected_paths) == :all}
  indeterminate={select_all_state(@projects, @selected_paths) == :some}
  phx-hook="IndeterminateCheckbox"
  class="w-4 h-4 mr-2 rounded bg-gray-700 border-gray-600 text-blue-500 focus:ring-blue-500 focus:ring-offset-gray-800"
/>
```

**Note:** The indeterminate state requires a JS hook. Add this to your hooks in `app.js`:

```javascript
Hooks.IndeterminateCheckbox = {
  mounted() {
    this.el.indeterminate = this.el.getAttribute("indeterminate") === "true"
  },
  updated() {
    this.el.indeterminate = this.el.getAttribute("indeterminate") === "true"
  }
}
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs apps/orchestrator_web/assets/js/app.js
git commit -m "feat(project-picker): add select all checkbox"
```

---

## Task 5: Add delete selected functionality

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

Add to the "edit mode" describe block:

```elixir
test "delete_selected removes projects and exits edit mode", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  OrchestratorWeb.RecentProjects.add("/home/user/project2")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Select first project
  view |> element("button[phx-value-path=\"/home/user/project1\"]") |> render_click()

  # Delete selected
  view |> element("button[phx-click=delete_selected]") |> render_click()

  # Should exit edit mode
  html = render(view)
  refute html =~ "Cancel"
  refute html =~ "Delete Selected"

  # project1 should be gone, project2 should remain
  refute html =~ "project1"
  assert html =~ "project2"
end

test "deleting all projects shows empty state", %{conn: conn} do
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  {:ok, view, _html} = live(conn, "/")

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()

  # Select all
  view |> element("input[phx-click=toggle_select_all]") |> render_click()

  # Delete selected
  view |> element("button[phx-click=delete_selected]") |> render_click()

  # Should show empty state
  html = render(view)
  assert html =~ "No recent projects"

  # Edit button should not be visible
  refute html =~ "✎"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: FAIL (delete_selected not implemented)

**Step 3: Write minimal implementation**

Add event handler:

```elixir
@impl true
def handle_event("delete_selected", _params, socket) do
  selected = socket.assigns.selected_paths
  paths_to_remove = MapSet.to_list(selected)

  RecentProjects.remove(paths_to_remove)
  projects = RecentProjects.list()

  {:noreply,
   socket
   |> assign(:projects, projects)
   |> assign(:edit_mode, false)
   |> assign(:selected_paths, MapSet.new())}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs --only describe:"edit mode"`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git commit -m "feat(project-picker): add delete selected functionality"
```

---

## Task 6: Final integration test

**Files:**
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write comprehensive integration test**

Add to the "edit mode" describe block:

```elixir
test "full edit mode workflow", %{conn: conn} do
  # Setup: add 3 projects
  OrchestratorWeb.RecentProjects.add("/home/user/project1")
  OrchestratorWeb.RecentProjects.add("/home/user/project2")
  OrchestratorWeb.RecentProjects.add("/home/user/project3")
  {:ok, view, _html} = live(conn, "/")

  # Verify initial state
  html = render(view)
  assert html =~ "project1"
  assert html =~ "project2"
  assert html =~ "project3"
  assert html =~ "✎"

  # Enter edit mode
  view |> element("button[phx-click=toggle_edit_mode]") |> render_click()
  html = render(view)
  assert html =~ "Done"
  assert html =~ "Cancel"
  assert html =~ "Delete Selected (0)"

  # Select two projects
  view |> element("button[phx-value-path=\"/home/user/project1\"]") |> render_click()
  view |> element("button[phx-value-path=\"/home/user/project3\"]") |> render_click()
  assert render(view) =~ "Delete Selected (2)"

  # Delete them
  view |> element("button[phx-click=delete_selected]") |> render_click()

  # Verify result
  html = render(view)
  refute html =~ "project1"
  assert html =~ "project2"
  refute html =~ "project3"
  refute html =~ "Cancel"  # exited edit mode
  assert html =~ "✎"  # can enter edit mode again
end
```

**Step 2: Run full test suite**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

Expected: All tests pass

**Step 3: Run entire project test suite**

Run: `mix test`

Expected: All tests pass

**Step 4: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git commit -m "test(project-picker): add full edit mode workflow test"
```

---

## Summary

| Task | Description | Files |
|------|-------------|-------|
| 1 | RecentProjects.remove/1 | recent_projects.ex, test |
| 2 | Edit mode state & toggle | project_picker_live.ex, test |
| 3 | Project selection checkboxes | project_picker_live.ex, test |
| 4 | Select all checkbox | project_picker_live.ex, test, app.js |
| 5 | Delete selected functionality | project_picker_live.ex, test |
| 6 | Integration test | test only |
