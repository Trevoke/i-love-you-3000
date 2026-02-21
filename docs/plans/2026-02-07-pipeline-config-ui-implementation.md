# Pipeline Configuration UI Redesign — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Reorganize the project dashboard into a five-tab layout (Pipeline, Agents, Skills, Runs, Settings) with a split-view pipeline editor, so all configuration is one click away.

**Architecture:** Each tab is its own LiveView under a shared `live_session` that provides the project-scoped tab bar layout. The Pipeline tab uses a two-panel split view: DAG structure on the left, node/agent detail on the right. Existing components (DAG editor, agents page, settings page) are refactored from their current locations into the new tab structure. No data model changes — all persistence stays the same.

**Tech Stack:** Phoenix LiveView, Tailwind CSS, existing `.ilyk3k/` file-based persistence

**Design doc:** `docs/plans/2026-02-07-pipeline-config-ui-design.md`

---

### Task 1: Create Project Tab Bar Component

Create a shared function component that renders the tab navigation bar. This is the foundation for all subsequent tasks.

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/project_tabs.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/components/project_tabs_test.exs`

**Step 1: Write the test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/components/project_tabs_test.exs
defmodule OrchestratorWebWeb.Components.ProjectTabsTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.ProjectTabs

  describe "tab_bar/1" do
    test "renders all five tabs" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      assert html =~ "Pipeline"
      assert html =~ "Agents"
      assert html =~ "Skills"
      assert html =~ "Runs"
      assert html =~ "Settings"
    end

    test "highlights the current tab" do
      assigns = %{project_name: "my-project", current_tab: :agents}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      # Current tab should have active styling (border-cyan-400)
      # Parse to check the Agents link has the active class
      assert html =~ ~r/Agents.*border-cyan-400/s || html =~ ~r/border-cyan-400.*Agents/s
    end

    test "generates correct links for each tab" do
      assigns = %{project_name: "test-proj", current_tab: :pipeline}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      assert html =~ ~s(/projects/test-proj/pipeline)
      assert html =~ ~s(/projects/test-proj/agents)
      assert html =~ ~s(/projects/test-proj/skills)
      assert html =~ ~s(/projects/test-proj/runs)
      assert html =~ ~s(/projects/test-proj/settings)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/components/project_tabs_test.exs --trace`
Expected: FAIL (module not found)

**Step 3: Implement the component**

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/components/project_tabs.ex
defmodule OrchestratorWebWeb.Components.ProjectTabs do
  use Phoenix.Component

  @tabs [
    {:pipeline, "Pipeline"},
    {:agents, "Agents"},
    {:skills, "Skills"},
    {:runs, "Runs"},
    {:settings, "Settings"}
  ]

  attr :project_name, :string, required: true
  attr :current_tab, :atom, required: true

  def tab_bar(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <nav class="flex gap-1 px-6 bg-gray-800 border-b border-gray-700">
      <.tab_link
        :for={{tab_id, label} <- @tabs}
        tab={tab_id}
        label={label}
        current={@current_tab}
        href={tab_href(@project_name, tab_id)}
      />
    </nav>
    """
  end

  attr :tab, :atom, required: true
  attr :label, :string, required: true
  attr :current, :atom, required: true
  attr :href, :string, required: true

  defp tab_link(assigns) do
    ~H"""
    <a
      href={@href}
      class={[
        "px-4 py-3 text-sm font-medium border-b-2 -mb-px transition-colors",
        if(@tab == @current,
          do: "border-cyan-400 text-cyan-400",
          else: "border-transparent text-gray-400 hover:text-gray-200 hover:border-gray-600"
        )
      ]}
    >
      {@label}
    </a>
    """
  end

  defp tab_href(project_name, tab_id) do
    "/projects/#{project_name}/#{tab_id}"
  end
end
```

**Step 4: Run test to verify it passes**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/components/project_tabs_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/components/project_tabs.ex apps/orchestrator_web/test/orchestrator_web_web/components/project_tabs_test.exs
git commit -m "feat: add ProjectTabs component for tabbed project navigation"
```

---

### Task 2: Create Project Layout with Header + Tab Bar

Create a shared layout component that wraps all project-scoped pages with the header and tab bar. This replaces the per-page headers that currently exist in `pipeline_list_live.ex`, `agents_live.ex`, and `project_settings_live.ex`.

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/project_layout.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/components/project_layout_test.exs`

**Step 1: Write the test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/components/project_layout_test.exs
defmodule OrchestratorWebWeb.Components.ProjectLayoutTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.ProjectLayout

  describe "project_layout/1" do
    test "renders header with project name" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>Tab content here</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "my-project"
      assert html =~ "Orchestrator"
    end

    test "renders tab bar" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>content</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "Pipeline"
      assert html =~ "Agents"
      assert html =~ "Skills"
      assert html =~ "Runs"
      assert html =~ "Settings"
    end

    test "renders inner content" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>My unique tab content</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "My unique tab content"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/components/project_layout_test.exs --trace`
Expected: FAIL

**Step 3: Implement**

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/components/project_layout.ex
defmodule OrchestratorWebWeb.Components.ProjectLayout do
  use Phoenix.Component

  alias OrchestratorWebWeb.Components.ProjectTabs

  attr :project_name, :string, required: true
  attr :current_tab, :atom, required: true
  slot :inner_block, required: true

  def project_layout(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <header class="bg-gray-800 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">|</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
      </header>
      <ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />
      <div class="flex-1 flex flex-col">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
```

**Step 4: Run test to verify it passes**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/components/project_layout_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/components/project_layout.ex apps/orchestrator_web/test/orchestrator_web_web/components/project_layout_test.exs
git commit -m "feat: add ProjectLayout component with header and tab bar"
```

---

### Task 3: Update Router and Add New Tab Routes

Add the new tab routes. Keep old routes temporarily for backwards compatibility — we'll remove them in the cleanup task.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`

**Step 1: Update the router**

Add these routes inside the existing `scope "/", OrchestratorWebWeb` block, after the existing routes:

```elixir
# New tabbed routes
live "/projects/:project_name/pipeline", PipelineLive, :index
live "/projects/:project_name/agents", AgentsLive, :index
live "/projects/:project_name/skills", SkillsLive, :index
live "/projects/:project_name/runs", RunsLive, :index
```

The existing `/projects/:project_name` route will be modified to redirect to `/projects/:project_name/runs` (the default landing tab). The settings route `/projects/:project_name/settings` already exists and stays.

Modify the router to look like:

```elixir
scope "/", OrchestratorWebWeb do
  pipe_through :browser

  live "/", ProjectPickerLive, :index

  # Tabbed project views
  live "/projects/:project_name/pipeline", PipelineLive, :index
  live "/projects/:project_name/agents", AgentsLive, :index
  live "/projects/:project_name/skills", SkillsLive, :index
  live "/projects/:project_name/runs", RunsLive, :index
  live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index

  # Legacy route — redirect to runs tab
  live "/projects/:project_name", PipelineListLive, :index

  # Pipeline detail (unchanged)
  live "/projects/:project_name/runs/:run_id", PipelineDetailLive, :index

  # Old settings/agents route — keep temporarily for backwards compatibility
  live "/projects/:project_name/settings/agents", Settings.AgentsLive, :index
end
```

**Note:** `PipelineLive`, `AgentsLive`, `SkillsLive`, and `RunsLive` don't exist yet. Create stub modules so the router compiles. They will be implemented in subsequent tasks.

**Step 2: Create stub LiveViews**

Create minimal stub modules so the app compiles:

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex
defmodule OrchestratorWebWeb.PipelineLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, assign(socket, :project_name, project_name)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:pipeline}
    >
      <div class="p-6 text-gray-400">Pipeline editor — coming soon</div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end
end
```

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex
defmodule OrchestratorWebWeb.AgentsLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, assign(socket, :project_name, project_name)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:agents}
    >
      <div class="p-6 text-gray-400">Agents — coming soon</div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end
end
```

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex
defmodule OrchestratorWebWeb.SkillsLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, assign(socket, :project_name, project_name)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:skills}
    >
      <div class="p-6 text-gray-400">Skills — coming soon</div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end
end
```

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/runs_live.ex
defmodule OrchestratorWebWeb.RunsLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, assign(socket, :project_name, project_name)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:runs}
    >
      <div class="p-6 text-gray-400">Runs — coming soon</div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end
end
```

**Step 3: Verify compilation**

Run: `mix compile --warnings-as-errors`
Expected: Compiles without errors

**Step 4: Run existing tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/ --trace`
Expected: All existing tests still pass (old routes still work)

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/router.ex apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/runs_live.ex
git commit -m "feat: add tabbed routes with stub LiveViews for project navigation"
```

---

### Task 4: Runs Tab — Move Pipeline List Content

Move the content from `PipelineListLive` (design docs accordion, run list, chat panel, lead agent management) into the new `RunsLive`. This is the largest content move since it includes all the real-time PubSub integration and lead agent chat.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/runs_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex` (add redirect)
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs` (update routes)
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/runs_live_test.exs`

**Step 1: Write the test for RunsLive**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/runs_live_test.exs
defmodule OrchestratorWebWeb.RunsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("runs_live_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_path: project_dir}
  end

  test "renders with project layout and Runs tab active", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/runs")
    html = render(view)

    # Tab bar present with Runs highlighted
    assert html =~ "Pipeline"
    assert html =~ "Agents"
    assert html =~ "Runs"
    assert html =~ "test-project"
    assert html =~ "Design Documents"
  end

  test "shows design docs", %{conn: conn, project_path: project_path} do
    File.write!(Path.join(project_path, "docs/plans/my-feature-design.md"), "# Feature")

    {:ok, view, _html} = live(conn, "/projects/test-project/runs")
    html = render(view)

    assert html =~ "my-feature-design.md"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/runs_live_test.exs --trace`
Expected: FAIL (stub RunsLive doesn't have the content yet)

**Step 3: Move PipelineListLive content into RunsLive**

Copy the full implementation from `pipeline_list_live.ex` into `runs_live.ex`, but:

1. Wrap the render output in `<ProjectLayout.project_layout>` with `current_tab={:runs}`
2. Remove the old header (it's now in ProjectLayout)
3. Keep all PubSub subscriptions, handle_info, handle_event, helper functions
4. Keep the ChatPanel and DAGEditor live components (chat stays on Runs tab for now since it's tied to lead agent lifecycle)

The key changes to the render function:
- Remove the `<header>` block (lines 48-77 of pipeline_list_live.ex)
- Wrap everything in `<ProjectLayout.project_layout project_name={@project_name} current_tab={:runs}>`
- Keep the loading spinner, main content, DAGEditor, and ChatPanel

Add a "Chat" button and "Reset Lead" button in the top-right area of the runs content (since we removed the header where they lived).

**Step 4: Update PipelineListLive to redirect**

Replace the `mount/3` in `pipeline_list_live.ex` to redirect to the new Runs tab:

```elixir
@impl true
def mount(%{"project_name" => project_name}, _session, socket) do
  {:ok, push_navigate(socket, to: "/projects/#{project_name}/runs")}
end
```

Keep the rest of the module intact temporarily (it may be referenced by tests).

**Step 5: Update existing tests**

Update `pipeline_list_live_test.exs` routes from `/projects/test-project` to `/projects/test-project/runs`. Or create a new test file for RunsLive and mark the old tests as testing the redirect.

**Step 6: Run tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/runs_live_test.exs --trace`
Expected: PASS

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/ --trace`
Expected: All tests pass (some pipeline_list tests may need route updates)

**Step 7: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/runs_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex apps/orchestrator_web/test/
git commit -m "feat: move pipeline list content to Runs tab with project layout"
```

---

### Task 5: Settings Tab — Wrap in Project Layout

Update `ProjectSettingsLive` to use the shared project layout instead of its own header. Remove the "Agent Configurations" link (agents now have their own tab).

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/settings/project_settings_live.ex`

**Step 1: Update the render function**

Replace the current render (which has its own back link, title, and agent config link) with:

```elixir
@impl true
def render(assigns) do
  ~H"""
  <OrchestratorWebWeb.Components.ProjectLayout.project_layout
    project_name={@project_name}
    current_tab={:settings}
  >
    <div class="p-6">
      <div class="max-w-2xl">
        <h2 class="text-xl font-semibold mb-6">Project Settings</h2>

        <.form for={@form} phx-submit="save" class="space-y-6">
          <div class="bg-gray-800 rounded-lg p-6">
            <h3 class="text-lg font-semibold mb-4">Pipeline Settings</h3>

            <div>
              <label class="block text-sm font-medium text-gray-300 mb-2">
                Max Workers
              </label>
              <input
                type="number"
                name="max_workers"
                min="1"
                max="10"
                value={@form[:max_workers]}
                class="w-32 px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100"
              />
              <p class="text-sm text-gray-400 mt-1">
                Maximum parallel agents during fan-out execution
              </p>
            </div>
          </div>

          <button
            type="submit"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
          >
            Save Settings
          </button>
        </.form>
      </div>
    </div>
  </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
  """
end
```

**Step 2: Verify compilation and test**

Run: `mix compile`
Run: `MIX_ENV=test mix test apps/orchestrator_web/test/ --trace`
Expected: PASS

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/settings/project_settings_live.ex
git commit -m "refactor: wrap Settings tab in shared project layout"
```

---

### Task 6: Agents Tab — Move and Enhance

Move the agent management UI from `Settings.AgentsLive` into the new top-level `AgentsLive`. Add pipeline usage indicators showing which nodes reference each agent.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/agents_live_test.exs`

**Step 1: Write the test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/agents_live_test.exs
defmodule OrchestratorWebWeb.AgentsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{AgentConfig, DAG}

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("agents_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Agents tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/agents")
    assert html =~ "Agents"
    assert html =~ "test-project"
  end

  test "lists existing agent configs", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "my-agent", type: :worker, system_prompt: "hello"}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "my-agent"
    assert html =~ "worker"
  end

  test "shows pipeline usage for agents", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "implement", type: :worker, system_prompt: "impl"}, project_dir)

    dag = %DAG{
      nodes: [%DAG.Node{id: "impl-node", name: "Implement", agent_config: "implement"}],
      edges: []
    }
    DAG.save(project_dir, dag)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "impl-node"
  end

  test "shows 'Not used' for agents not in pipeline", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "unused-agent", type: :worker, system_prompt: "hi"}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "Not used"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/agents_live_test.exs --trace`
Expected: FAIL

**Step 3: Implement AgentsLive**

Replace the stub in `agents_live.ex` with the full implementation. Base it on the existing `Settings.AgentsLive` code but:

1. Wrap in `<ProjectLayout.project_layout current_tab={:agents}>`
2. Remove the back link
3. Add pipeline usage indicators: load the DAG in mount, compute which nodes reference each agent
4. Add a "Duplicate" button per agent card
5. Show system prompt preview (first ~100 chars) on each card

Key additions to mount:

```elixir
dag = DAG.load(project_path)
# Build a map of agent_name => [node_ids that use it]
agent_usage =
  dag.nodes
  |> Enum.filter(& &1.agent_config)
  |> Enum.group_by(& &1.agent_config)
  |> Map.new(fn {name, nodes} -> {name, Enum.map(nodes, & &1.id)} end)
```

Pass `agent_usage` to the template to show "Used by: node-x, node-y" or "Not used in pipeline" per agent card.

**Step 4: Run tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/agents_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/agents_live_test.exs
git commit -m "feat: implement Agents tab with pipeline usage indicators"
```

---

### Task 7: Skills Tab — New Page

Create the Skills tab with skill listing, markdown preview, and create/edit/delete actions.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/skills_live_test.exs`

**Step 1: Write the test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/skills_live_test.exs
defmodule OrchestratorWebWeb.SkillsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias OrchestratorWeb.Skills
  alias Orchestrator.AgentConfig

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("skills_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Skills tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/skills")
    assert html =~ "Skills"
    assert html =~ "test-project"
  end

  test "lists existing skills", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "test-skill", %Skills.Skill{
      filename: "test-skill",
      name: "Test Skill",
      description: "A test skill",
      content: "# Test\n\nDo the test thing."
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")
    html = render(view)

    assert html =~ "Test Skill"
    assert html =~ "A test skill"
  end

  test "shows agent usage for skills", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "my-skill", %Skills.Skill{
      filename: "my-skill", name: "My Skill", description: "desc", content: "content"
    })
    AgentConfig.save(%AgentConfig{
      name: "impl-agent", type: :worker, system_prompt: "hi", skills: ["my-skill"]
    }, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")
    html = render(view)

    assert html =~ "impl-agent"
  end

  test "clicking a skill expands its content", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "expand-skill", %Skills.Skill{
      filename: "expand-skill", name: "Expand Skill", description: "desc",
      content: "# Detailed Instructions\n\nStep one: do the thing."
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")

    html = view |> element("[phx-click='toggle_skill'][phx-value-name='expand-skill']") |> render_click()

    assert html =~ "Detailed Instructions"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/skills_live_test.exs --trace`
Expected: FAIL

**Step 3: Implement SkillsLive**

Replace the stub with full implementation:

```elixir
defmodule OrchestratorWebWeb.SkillsLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWeb.Skills
  alias OrchestratorWeb.Skills.Skill
  alias Orchestrator.AgentConfig

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    skills = Skills.list(project_path)
    configs = AgentConfig.list(project_path)

    # Build skill_name => [agent_names] usage map
    skill_usage =
      configs
      |> Enum.flat_map(fn config ->
        Enum.map(config.skills, fn skill -> {skill, config.name} end)
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:skills, skills)
     |> assign(:skill_usage, skill_usage)
     |> assign(:expanded, nil)
     |> assign(:editing, nil)
     |> assign(:form, nil)}
  end

  # ... render with ProjectLayout wrapper, skill list cards,
  # expanded content with raw markdown display,
  # create/edit form, delete with confirmation
end
```

Key implementation details:
- Each skill card shows: name, description, usage ("Used by: agent-x, agent-y" or "Not used")
- Clicking a card toggles `expanded` assign to that skill's filename
- When expanded, show the full SKILL.md content (raw markdown in a `<pre>` or simple rendered block)
- "Create Skill" button opens a form with name, description, and content textarea
- "Edit" opens the same form pre-populated
- "Delete" with `data-confirm` warning if skill is used by agents

**Step 4: Run tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/skills_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/skills_live_test.exs
git commit -m "feat: implement Skills tab with usage indicators and content viewer"
```

---

### Task 8: Pipeline Tab — Left Panel (DAG List)

Transform the Pipeline tab from a stub into the split-view layout. Start with just the left panel: a non-modal DAG node list with selection highlighting.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs`

**Step 1: Write the test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs
defmodule OrchestratorWebWeb.PipelineLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.DAG

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("pipeline_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))

    dag = %DAG{
      nodes: [
        %DAG.Node{id: "write-plan", name: "Write Plan", agent_config: "write-plan"},
        %DAG.Node{id: "implement", name: "Implement", agent_config: "implement"}
      ],
      edges: [%DAG.Edge{from: "write-plan", to: "implement"}]
    }
    DAG.save(project_dir, dag)

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Pipeline tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/pipeline")
    assert html =~ "Pipeline"
    assert html =~ "test-project"
  end

  test "shows DAG nodes in left panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")
    html = render(view)

    assert html =~ "Write Plan"
    assert html =~ "Implement"
  end

  test "clicking a node selects it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    html = view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()

    # Should show selection indicator and right panel content
    assert html =~ "implement"
  end

  test "shows 'select a node' message when nothing selected", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")
    html = render(view)

    assert html =~ "Select a node"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs --trace`
Expected: FAIL

**Step 3: Implement left panel**

Replace the pipeline_live.ex stub with a split-view layout. The left panel reuses the DAG item rendering logic from `DAGEditor` but without the modal wrapper:

```elixir
defmodule OrchestratorWebWeb.PipelineLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.DAG
  alias Orchestrator.AgentConfig

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    dag = DAG.load(project_path)
    items = DAG.list_items(dag)
    configs = AgentConfig.list(project_path)

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:dag, dag)
     |> assign(:items, items)
     |> assign(:available_configs, configs)
     |> assign(:selected_node_id, nil)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:pipeline}
    >
      <div class="flex-1 flex">
        <%!-- Left panel: DAG structure --%>
        <div class="w-1/2 border-r border-gray-700 flex flex-col">
          <div class="px-4 py-3 border-b border-gray-700 flex gap-2">
            <button phx-click="add_node" class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white">
              + Add Node
            </button>
            <button phx-click="add_fan_out" class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300">
              + Fan Out
            </button>
            <button phx-click="add_fan_in" class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300">
              + Fan In
            </button>
            <button
              :if={@selected_node_id}
              phx-click="delete_item"
              phx-value-id={@selected_node_id}
              class="px-3 py-1.5 text-sm rounded bg-red-600 hover:bg-red-700 text-white ml-auto"
            >
              Delete
            </button>
          </div>
          <div class="flex-1 overflow-y-auto p-4" id="dag-items" phx-hook="Sortable">
            <div :for={item <- @items} class="mb-2" data-id={item.id}>
              <%!-- Node rendering (similar to DAGEditor but with selection) --%>
              <%= if item.type == :node do %>
                <div
                  phx-click="select_node"
                  phx-value-id={item.id}
                  class={[
                    "flex items-center gap-2 p-3 rounded-lg border cursor-pointer transition-colors",
                    if(item.id == @selected_node_id,
                      do: "bg-gray-600 border-cyan-400",
                      else: "bg-gray-700 border-gray-600 hover:border-gray-500"
                    )
                  ]}
                >
                  <span class="drag-handle cursor-move text-gray-500">≡</span>
                  <div class="flex-1">
                    <div class="font-medium text-gray-100">{item.node.name}</div>
                    <div :if={item.node.agent_config} class="text-sm text-gray-400">
                      {item.node.agent_config}
                    </div>
                  </div>
                </div>
              <% else %>
                <%!-- Fan marker rendering (same as DAGEditor) --%>
                <div class="flex items-center gap-2 py-2">
                  <div class="flex-1 border-t border-dashed border-gray-600"></div>
                  <span class={[
                    "px-3 py-1 text-sm rounded",
                    item.type == :fan_out && "bg-green-900 text-green-300",
                    item.type == :fan_in && "bg-purple-900 text-purple-300"
                  ]}>
                    {if item.type == :fan_out, do: "⑂ FAN OUT", else: "⑀ FAN IN"}
                  </span>
                  <div class="flex-1 border-t border-dashed border-gray-600"></div>
                </div>
              <% end %>
            </div>
          </div>
        </div>

        <%!-- Right panel: Node detail --%>
        <div class="w-1/2 overflow-y-auto">
          <div :if={@selected_node_id == nil} class="p-6 text-center text-gray-500">
            <p class="text-lg">Select a node to edit</p>
            <p class="text-sm mt-2">{length(@dag.nodes)} nodes in pipeline</p>
          </div>
          <%!-- Node detail panel will be added in Task 9 --%>
        </div>
      </div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end

  # Event handlers for add_node, add_fan_out, add_fan_in, delete_item, select_node, reorder
  # Port from DAGEditor with minor changes (no modal close, add select_node)
end
```

Port the DAG manipulation event handlers (`add_node`, `add_fan_out`, `add_fan_in`, `delete_item`, `reorder`) from `dag_editor.ex`. Add `select_node` event handler:

```elixir
def handle_event("select_node", %{"id" => id}, socket) do
  {:noreply, assign(socket, :selected_node_id, id)}
end
```

**Step 4: Run tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs
git commit -m "feat: implement Pipeline tab left panel with DAG node list and selection"
```

---

### Task 9: Pipeline Tab — Right Panel (Node Detail + Agent Config)

Add the right panel that shows the selected node's properties and its agent config, all editable inline.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs`

**Step 1: Write the test**

Add to the existing `pipeline_live_test.exs`:

```elixir
describe "right panel - node detail" do
  test "shows node properties when selected", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    html = view |> element("[phx-click='select_node'][phx-value-id='write-plan']") |> render_click()

    assert html =~ "Write Plan"
    assert html =~ "write-plan"  # agent config name
  end

  test "shows agent config fields when node has agent", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{
      name: "write-plan",
      type: :worker,
      system_prompt: "You write implementation plans",
      skills: ["write-plan"]
    }, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    html = view |> element("[phx-click='select_node'][phx-value-id='write-plan']") |> render_click()

    assert html =~ "You write implementation plans"
    assert html =~ "worker"
  end

  test "can save node name changes", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    view |> element("[phx-click='select_node'][phx-value-id='write-plan']") |> render_click()

    view
    |> form("#node-form", %{"name" => "Write Implementation Plan", "description" => "Creates plans"})
    |> render_submit()

    # Reload the page and verify persisted
    {:ok, view2, _html} = live(build_conn(), "/projects/test-project/pipeline")
    html = render(view2)

    assert html =~ "Write Implementation Plan"
  end

  test "can save agent config changes from pipeline tab", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{
      name: "implement",
      type: :worker,
      system_prompt: "Original prompt",
      skills: []
    }, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/pipeline")

    view |> element("[phx-click='select_node'][phx-value-id='implement']") |> render_click()

    view
    |> form("#agent-config-form", %{"system_prompt" => "Updated prompt from pipeline"})
    |> render_submit()

    # Verify persisted
    {:ok, updated} = AgentConfig.load("implement", project_dir)
    assert updated.system_prompt == "Updated prompt from pipeline"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs --trace`
Expected: FAIL (right panel not implemented yet)

**Step 3: Implement right panel**

Add to the render function, replacing the placeholder `<%!-- Node detail panel will be added in Task 9 --%>`:

When a node is selected, load the node data and its agent config. Add two forms:

1. **Node properties form** (`#node-form`): name, description, agent_config dropdown, prompt override textarea
2. **Agent config form** (`#agent-config-form`): type, system_prompt, skills checkboxes, requires_approval, on_failure_prompt

Add a computed assign for the selected node and its agent config:

```elixir
defp selected_node(dag, node_id) do
  Enum.find(dag.nodes, &(&1.id == node_id))
end

defp selected_agent_config(configs, node) do
  if node && node.agent_config do
    Enum.find(configs, &(&1.name == node.agent_config))
  end
end

defp nodes_using_agent(dag, agent_name) do
  dag.nodes
  |> Enum.filter(&(&1.agent_config == agent_name))
  |> Enum.map(& &1.id)
end
```

Add event handlers:
- `save_node` — save node properties to DAG (name, description, agent_config, prompt)
- `save_agent_config` — save agent config to disk (shared config)

Show "Shared config — also used by: X, Y" when multiple nodes reference the same agent.

**Step 4: Run tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_live_test.exs
git commit -m "feat: implement Pipeline tab right panel with node detail and agent config editing"
```

---

### Task 10: Cross-Links Between Tabs

Add navigational links between tabs so users can follow relationships:
- Pipeline tab: agent name links to Agents tab
- Agents tab: "used by node X" links to Pipeline tab with node selected
- Skills tab: "used by agent Y" links to Agents tab

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex`

**Step 1: Add cross-links**

In the Pipeline tab right panel, make the agent name a link:
```heex
<a href={"/projects/#{@project_name}/agents?highlight=#{agent_config.name}"}
   class="text-cyan-400 hover:text-cyan-300">
  {agent_config.name}
</a>
```

In the Agents tab, make "used by" node references link back:
```heex
<a href={"/projects/#{@project_name}/pipeline?select=#{node_id}"}
   class="text-cyan-400 hover:text-cyan-300">
  {node_id}
</a>
```

In the Skills tab, make "used by" agent references link:
```heex
<a href={"/projects/#{@project_name}/agents?highlight=#{agent_name}"}
   class="text-cyan-400 hover:text-cyan-300">
  {agent_name}
</a>
```

**Step 2: Handle query params in mount**

In each tab's mount, read optional query params and set initial selection:

```elixir
# PipelineLive
def mount(%{"project_name" => name}, _session, socket) do
  # ...existing mount code...
  # handle_params will set initial selection from query params
  {:ok, socket}
end

def handle_params(%{"select" => node_id}, _uri, socket) do
  {:noreply, assign(socket, :selected_node_id, node_id)}
end
def handle_params(_params, _uri, socket), do: {:noreply, socket}
```

```elixir
# AgentsLive
def handle_params(%{"highlight" => agent_name}, _uri, socket) do
  {:noreply, assign(socket, :highlighted, agent_name)}
end
def handle_params(_params, _uri, socket), do: {:noreply, socket}
```

**Step 3: Test manually**

Run: `mix phx.server`
Navigate to http://localhost:4002/projects/{your-project}/pipeline
Click a node, click agent name link — should go to Agents tab with that agent highlighted.

**Step 4: Run all tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/ --trace`
Expected: All pass

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/agents_live.ex apps/orchestrator_web/lib/orchestrator_web_web/live/skills_live.ex
git commit -m "feat: add cross-tab navigation links between Pipeline, Agents, and Skills"
```

---

### Task 11: Update PipelineDetailLive Header

The pipeline detail page (`/runs/{id}`) currently has its own header with Settings/Chat/Edit buttons. Update it to use the project layout tab bar too, so the navigation is consistent. The Runs tab should be highlighted.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`

**Step 1: Update the render function**

Wrap the existing content in `<ProjectLayout.project_layout>`. Keep all the existing functionality (agent panels, chat, DAG editor modal, pipeline progress) — just replace the header.

Move the run-specific header info (run_id, design doc, agent count, action buttons) into a sub-header below the tab bar.

**Step 2: Verify**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs --trace`
Expected: All pass (content is the same, just wrapped differently)

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
git commit -m "refactor: wrap pipeline detail page in shared project layout"
```

---

### Task 12: Cleanup

Remove old routes, redirect stubs, and unused code now that the new tab structure is in place.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex` (remove old routes)
- Delete or simplify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex` (keep only redirect)
- Update: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs` (test redirect only)
- Remove: the `/settings/agents` route (agents now at `/agents`)
- Update: any links in other files that point to old routes

**Step 1: Clean up router**

Remove the `/settings/agents` route. The old `/projects/:project_name` route should stay as a redirect to `/runs`.

```elixir
scope "/", OrchestratorWebWeb do
  pipe_through :browser

  live "/", ProjectPickerLive, :index

  # Tabbed project views
  live "/projects/:project_name/pipeline", PipelineLive, :index
  live "/projects/:project_name/agents", AgentsLive, :index
  live "/projects/:project_name/skills", SkillsLive, :index
  live "/projects/:project_name/runs", RunsLive, :index
  live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index

  # Redirect old dashboard URL to Runs tab
  live "/projects/:project_name", PipelineListLive, :index

  # Pipeline detail
  live "/projects/:project_name/runs/:run_id", PipelineDetailLive, :index
end
```

**Step 2: Simplify PipelineListLive**

Reduce to just the redirect:

```elixir
defmodule OrchestratorWebWeb.PipelineListLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, push_navigate(socket, to: "/projects/#{project_name}/runs")}
  end

  @impl true
  def render(assigns), do: ~H""
end
```

**Step 3: Update pipeline_list_live_test.exs**

Keep one test verifying the redirect:

```elixir
test "redirects to /runs tab", %{conn: conn} do
  {:error, {:live_redirect, %{to: to}}} = live(conn, "/projects/test-project")
  assert to == "/projects/test-project/runs"
end
```

**Step 4: Update any stale links**

Search for links pointing to old routes:
- `/projects/#{project_name}/settings/agents` → `/projects/#{project_name}/agents`
- `/projects/#{project_name}` (as dashboard link) → keep as-is (redirects)

**Step 5: Run all tests**

Run: `MIX_ENV=test mix test apps/orchestrator_web/test/ --trace`
Expected: All pass

**Step 6: Commit**

```bash
git add -A
git commit -m "refactor: clean up old routes and simplify redirect stubs"
```

---

### Summary

| Task | What | Key files |
|------|------|-----------|
| 1 | Tab bar component | `components/project_tabs.ex` |
| 2 | Project layout (header + tabs) | `components/project_layout.ex` |
| 3 | Router + stub LiveViews | `router.ex`, 4 new stubs |
| 4 | Runs tab (move pipeline list) | `runs_live.ex`, `pipeline_list_live.ex` |
| 5 | Settings tab (wrap in layout) | `settings/project_settings_live.ex` |
| 6 | Agents tab (move + usage) | `agents_live.ex` |
| 7 | Skills tab (new) | `skills_live.ex` |
| 8 | Pipeline tab left panel | `pipeline_live.ex` |
| 9 | Pipeline tab right panel | `pipeline_live.ex` |
| 10 | Cross-links between tabs | All tab LiveViews |
| 11 | Pipeline detail layout | `pipeline_detail_live.ex` |
| 12 | Cleanup old routes | `router.ex`, test files |
