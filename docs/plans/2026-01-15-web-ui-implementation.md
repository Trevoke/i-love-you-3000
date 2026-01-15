# Web UI Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a Phoenix LiveView web UI with project picker, dashboard (DAG progress + activity feed), DAG editor, and chat panel.

**Architecture:** Add LiveView and Tailwind to existing orchestrator_web app. Create LiveView modules for each screen. Reuse existing PubSub infrastructure for real-time updates. File-based storage for skills and DAG in `<project>/.orchestrator/`.

**Tech Stack:** Phoenix LiveView 1.0, Tailwind CSS 4.0, Sortable.js (via JS hook), existing Phoenix channels

---

## Phase 1: LiveView & Tailwind Setup

### Task 1.1: Add LiveView Dependency

**Files:**
- Modify: `apps/orchestrator_web/mix.exs`

**Step 1: Add phoenix_live_view to deps**

```elixir
defp deps do
  [
    {:orchestrator, in_umbrella: true},
    {:phoenix, "~> 1.8.3"},
    {:phoenix_live_view, "~> 1.0"},
    {:phoenix_html, "~> 4.2"},
    {:telemetry_metrics, "~> 1.0"},
    {:telemetry_poller, "~> 1.0"},
    {:gettext, "~> 1.0"},
    {:jason, "~> 1.2"},
    {:dns_cluster, "~> 0.2.0"},
    {:bandit, "~> 1.5"}
  ]
end
```

**Step 2: Fetch deps**

Run: `mix deps.get`
Expected: phoenix_live_view and phoenix_html downloaded

**Step 3: Commit**

```bash
git add apps/orchestrator_web/mix.exs mix.lock
git commit -m "chore: add phoenix_live_view dependency"
```

---

### Task 1.2: Add LiveView Socket to Endpoint

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/endpoint.ex`

**Step 1: Add live_view socket after existing socket**

Find line 14-16 (the existing socket config) and add after it:

```elixir
  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]]
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/endpoint.ex
git commit -m "feat: add LiveView socket to endpoint"
```

---

### Task 1.3: Add LiveView and HTML Helpers to Web Module

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web.ex`

**Step 1: Add html helper function**

Add after the `controller` function (around line 47):

```elixir
def html do
  quote do
    use Phoenix.Component

    # Import convenience functions from controllers
    import Phoenix.Controller,
      only: [get_csrf_token: 0, view_module: 1, view_template: 1]

    # Include general helpers for rendering HTML
    unquote(html_helpers())
  end
end

defp html_helpers do
  quote do
    import Phoenix.HTML
    # Generates routes with verified paths
    unquote(verified_routes())
  end
end

def live_view do
  quote do
    use Phoenix.LiveView,
      layout: {OrchestratorWebWeb.Layouts, :app}

    unquote(html_helpers())
  end
end

def live_component do
  quote do
    use Phoenix.LiveComponent

    unquote(html_helpers())
  end
end
```

**Step 2: Update static_paths to include assets**

Change line 20 from:
```elixir
def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)
```
to:
```elixir
def static_paths, do: ~w(assets fonts images favicon.ico robots.txt js css)
```

**Step 3: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web.ex
git commit -m "feat: add LiveView and HTML helpers"
```

---

### Task 1.4: Create Root Layout

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/layouts.ex`
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/layouts/root.html.heex`
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/layouts/app.html.heex`

**Step 1: Create layouts module**

```elixir
defmodule OrchestratorWebWeb.Layouts do
  @moduledoc """
  Layout components for the web UI.
  """
  use OrchestratorWebWeb, :html

  embed_templates "layouts/*"
end
```

**Step 2: Create root layout template**

```heex
<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="csrf-token" content={get_csrf_token()} />
    <title>Orchestrator</title>
    <link rel="stylesheet" href="/css/app.css" />
    <script defer src="/js/app.js"></script>
  </head>
  <body class="bg-gray-900 text-gray-100 min-h-screen">
    {@inner_content}
  </body>
</html>
```

**Step 3: Create app layout template**

```heex
<main>
  <.flash_group flash={@flash} />
  {@inner_content}
</main>
```

**Step 4: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/components/
git commit -m "feat: add layout components"
```

---

### Task 1.5: Create Core Components

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/components/core_components.ex`

**Step 1: Create core components with flash**

```elixir
defmodule OrchestratorWebWeb.CoreComponents do
  @moduledoc """
  Core UI components.
  """
  use Phoenix.Component

  @doc """
  Renders flash messages.
  """
  attr :flash, :map, required: true
  attr :kind, :atom, values: [:info, :error], required: true

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = Phoenix.Flash.get(@flash, @kind)}
      class={[
        "fixed top-4 right-4 z-50 p-4 rounded-lg shadow-lg",
        @kind == :info && "bg-blue-600 text-white",
        @kind == :error && "bg-red-600 text-white"
      ]}
    >
      {msg}
    </div>
    """
  end

  @doc """
  Renders a group of flash messages.
  """
  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <.flash flash={@flash} kind={:info} />
    <.flash flash={@flash} kind={:error} />
    """
  end

  @doc """
  Renders a button.
  """
  attr :type, :string, default: "button"
  attr :class, :string, default: ""
  attr :rest, :global
  slot :inner_block, required: true

  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[
        "px-4 py-2 rounded-lg font-medium transition-colors",
        "bg-blue-600 hover:bg-blue-700 text-white",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  Renders a panel/card.
  """
  attr :title, :string, default: nil
  attr :class, :string, default: ""
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <div class={["bg-gray-800 rounded-lg border border-gray-700", @class]}>
      <div :if={@title} class="px-4 py-3 border-b border-gray-700">
        <h3 class="font-semibold text-gray-100">{@title}</h3>
      </div>
      <div class="p-4">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
```

**Step 2: Import core components in web module**

Add to the `html_helpers` function in `orchestrator_web_web.ex`:

```elixir
defp html_helpers do
  quote do
    import Phoenix.HTML
    import OrchestratorWebWeb.CoreComponents
    # Generates routes with verified paths
    unquote(verified_routes())
  end
end
```

**Step 3: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/components/core_components.ex
git add apps/orchestrator_web/lib/orchestrator_web_web.ex
git commit -m "feat: add core UI components"
```

---

### Task 1.6: Add Browser Pipeline to Router

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`

**Step 1: Add browser pipeline and root route**

```elixir
defmodule OrchestratorWebWeb.Router do
  use OrchestratorWebWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {OrchestratorWebWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", OrchestratorWebWeb do
    pipe_through :browser

    live "/", ProjectPickerLive, :index
    live "/projects/:project_name", DashboardLive, :index
  end

  scope "/api", OrchestratorWebWeb do
    pipe_through :api
  end
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Warning about missing ProjectPickerLive and DashboardLive (expected)

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/router.ex
git commit -m "feat: add browser pipeline and LiveView routes"
```

---

### Task 1.7: Setup Tailwind CSS

**Files:**
- Create: `apps/orchestrator_web/assets/css/app.css`
- Create: `apps/orchestrator_web/assets/js/app.js`
- Modify: `config/dev.exs`

**Step 1: Create CSS entry point**

```css
@import "tailwindcss";
```

**Step 2: Create JS entry point**

```javascript
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken}
})

liveSocket.connect()

window.liveSocket = liveSocket
```

**Step 3: Add Tailwind watcher to dev.exs**

Update the watchers config in `config/dev.exs`:

```elixir
config :orchestrator_web, OrchestratorWebWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "dD+3f5x1/GAAoS9oWSmbwum3yMXpnuzNG0bYGVkTYbHpao1j8Mpr8FGFjAYwj6rj",
  watchers: [
    tailwindcss: {Tailwind, :install_and_run, [:orchestrator_web, ~w(--watch)]}
  ]
```

**Step 4: Add Tailwind config to config.exs**

Add to `config/config.exs` before the import_config line:

```elixir
# Configure Tailwind
config :tailwind,
  version: "4.0.0",
  orchestrator_web: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/css/app.css
    ),
    cd: Path.expand("apps/orchestrator_web", __DIR__)
  ]
```

**Step 5: Add tailwind dependency to mix.exs**

Add to `apps/orchestrator_web/mix.exs` deps:

```elixir
{:tailwind, "~> 0.2", runtime: Mix.env() == :dev}
```

**Step 6: Add esbuild config to config.exs**

```elixir
# Configure esbuild
config :esbuild,
  version: "0.24.2",
  orchestrator_web: [
    args: ~w(
      js/app.js
      --bundle
      --target=es2020
      --outdir=../priv/static/js
      --external:/fonts/*
      --external:/images/*
    ),
    cd: Path.expand("apps/orchestrator_web/assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("deps", __DIR__)}
  ]
```

**Step 7: Add esbuild dependency**

Add to `apps/orchestrator_web/mix.exs` deps:

```elixir
{:esbuild, "~> 0.8", runtime: Mix.env() == :dev}
```

**Step 8: Update watchers to include esbuild**

```elixir
watchers: [
  tailwindcss: {Tailwind, :install_and_run, [:orchestrator_web, ~w(--watch)]},
  esbuild: {Esbuild, :install_and_run, [:orchestrator_web, ~w(--sourcemap=inline --watch)]}
]
```

**Step 9: Fetch deps and install assets**

Run: `mix deps.get && mix tailwind.install && mix esbuild.install`
Expected: Tailwind and esbuild binaries installed

**Step 10: Commit**

```bash
git add apps/orchestrator_web/assets/
git add apps/orchestrator_web/mix.exs
git add config/config.exs config/dev.exs
git add mix.lock
git commit -m "feat: setup Tailwind CSS and esbuild"
```

---

## Phase 2: Project Picker

### Task 2.1: Create RecentProjects Context Module

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web/recent_projects.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWeb.RecentProjectsTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.RecentProjects

  @test_config_dir System.tmp_dir!() |> Path.join("orchestrator_test_#{:rand.uniform(100000)}")

  setup do
    File.mkdir_p!(@test_config_dir)
    on_exit(fn -> File.rm_rf!(@test_config_dir) end)
    Application.put_env(:orchestrator_web, :config_dir, @test_config_dir)
    :ok
  end

  describe "list/0" do
    test "returns empty list when no recent file exists" do
      assert RecentProjects.list() == []
    end

    test "returns projects from recent file" do
      recent_file = Path.join(@test_config_dir, "recent.json")
      projects = [%{"path" => "/home/user/project1", "timestamp" => "2026-01-15T10:00:00Z"}]
      File.write!(recent_file, Jason.encode!(projects))

      result = RecentProjects.list()
      assert length(result) == 1
      assert hd(result).path == "/home/user/project1"
    end
  end

  describe "add/1" do
    test "adds project to recent list" do
      RecentProjects.add("/home/user/new-project")

      result = RecentProjects.list()
      assert length(result) == 1
      assert hd(result).path == "/home/user/new-project"
    end

    test "moves existing project to top" do
      RecentProjects.add("/home/user/project1")
      RecentProjects.add("/home/user/project2")
      RecentProjects.add("/home/user/project1")

      result = RecentProjects.list()
      assert length(result) == 2
      assert hd(result).path == "/home/user/project1"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs`
Expected: FAIL with "module RecentProjects is not available"

**Step 3: Write minimal implementation**

```elixir
defmodule OrchestratorWeb.RecentProjects do
  @moduledoc """
  Manages recent project history stored in ~/.config/orchestrator/recent.json
  """

  defstruct [:path, :timestamp]

  @default_config_dir Path.expand("~/.config/orchestrator")

  def list do
    case File.read(recent_file()) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, projects} -> Enum.map(projects, &to_struct/1) |> Enum.reject(&is_nil/1)
          _ -> []
        end
      _ -> []
    end
  end

  def add(path) do
    projects = list()
    expanded_path = Path.expand(path)
    timestamp = DateTime.utc_now() |> DateTime.to_iso8601()
    new_project = %__MODULE__{path: expanded_path, timestamp: timestamp}

    updated =
      [new_project | Enum.reject(projects, &(&1.path == expanded_path))]
      |> Enum.take(20)

    config_dir = config_dir()
    File.mkdir_p!(config_dir)
    File.write!(recent_file(), Jason.encode!(Enum.map(updated, &to_map/1)))
    :ok
  end

  defp config_dir do
    Application.get_env(:orchestrator_web, :config_dir, @default_config_dir)
  end

  defp recent_file do
    Path.join(config_dir(), "recent.json")
  end

  defp to_struct(%{"path" => path, "timestamp" => ts}), do: %__MODULE__{path: path, timestamp: ts}
  defp to_struct(_), do: nil

  defp to_map(%__MODULE__{path: path, timestamp: ts}), do: %{"path" => path, "timestamp" => ts}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web/recent_projects.ex
git add apps/orchestrator_web/test/orchestrator_web/recent_projects_test.exs
git commit -m "feat: add RecentProjects context module"
```

---

### Task 2.2: Create ProjectPickerLive

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWebWeb.ProjectPickerLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  @test_config_dir System.tmp_dir!() |> Path.join("orchestrator_picker_test_#{:rand.uniform(100000)}")

  setup do
    File.mkdir_p!(@test_config_dir)
    on_exit(fn -> File.rm_rf!(@test_config_dir) end)
    Application.put_env(:orchestrator_web, :config_dir, @test_config_dir)
    :ok
  end

  describe "mount" do
    test "renders project picker", %{conn: conn} do
      {:ok, view, html} = live(conn, "/")
      assert html =~ "Orchestrator"
      assert html =~ "Recent Projects"
    end
  end

  describe "project selection" do
    test "navigates to dashboard when project clicked", %{conn: conn} do
      # Add a recent project
      OrchestratorWeb.RecentProjects.add("/home/user/test-project")

      {:ok, view, _html} = live(conn, "/")
      assert render(view) =~ "test-project"
    end
  end
end
```

**Step 2: Add LiveViewTest to conn_case.ex**

Modify `apps/orchestrator_web/test/support/conn_case.ex` to include LiveView:

```elixir
defmodule OrchestratorWebWeb.ConnCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint OrchestratorWebWeb.Endpoint

      use OrchestratorWebWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import OrchestratorWebWeb.ConnCase
    end
  end

  setup tags do
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
```

**Step 3: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`
Expected: FAIL with undefined module ProjectPickerLive

**Step 4: Write minimal implementation**

```elixir
defmodule OrchestratorWebWeb.ProjectPickerLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWeb.RecentProjects

  @impl true
  def mount(_params, _session, socket) do
    projects = RecentProjects.list()

    {:ok,
     socket
     |> assign(:projects, projects)
     |> assign(:project_input, "")}
  end

  @impl true
  def handle_event("select_project", %{"name" => name}, socket) do
    RecentProjects.add(get_project_path(name))
    {:noreply, push_navigate(socket, to: ~p"/projects/#{name}")}
  end

  @impl true
  def handle_event("update_input", %{"value" => value}, socket) do
    {:noreply, assign(socket, :project_input, value)}
  end

  @impl true
  def handle_event("open_project", _params, socket) do
    name = socket.assigns.project_input |> String.trim()

    if name != "" do
      path = get_project_path(name)

      if File.dir?(path) do
        RecentProjects.add(path)
        {:noreply, push_navigate(socket, to: ~p"/projects/#{name}")}
      else
        {:noreply, put_flash(socket, :error, "Directory not found: #{path}")}
      end
    else
      {:noreply, socket}
    end
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  defp format_timestamp(nil), do: ""
  defp format_timestamp(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _} ->
        now = DateTime.utc_now()
        diff = DateTime.diff(now, dt, :second)

        cond do
          diff < 3600 -> "#{div(diff, 60)}m ago"
          diff < 86400 -> "#{div(diff, 3600)}h ago"
          true -> "#{div(diff, 86400)}d ago"
        end

      _ ->
        ""
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col items-center justify-center p-8">
      <h1 class="text-4xl font-bold text-gray-100 mb-12">Orchestrator</h1>

      <div class="w-full max-w-xl space-y-6">
        <.panel title="Recent Projects">
          <div :if={@projects == []} class="text-gray-400 italic">
            No recent projects
          </div>
          <div :if={@projects != []} class="space-y-2">
            <button
              :for={project <- @projects}
              phx-click="select_project"
              phx-value-name={Path.basename(project.path)}
              class="w-full text-left px-4 py-3 rounded-lg hover:bg-gray-700 transition-colors flex justify-between items-center"
            >
              <span class="flex items-center gap-2">
                <span class="text-gray-400">📁</span>
                <span class="text-gray-100">{Path.basename(project.path)}</span>
              </span>
              <span class="text-gray-500 text-sm">{format_timestamp(project.timestamp)}</span>
            </button>
          </div>
        </.panel>

        <.panel title="Open Project">
          <form phx-submit="open_project" class="flex gap-2">
            <input
              type="text"
              name="project_name"
              value={@project_input}
              phx-change="update_input"
              phx-debounce="100"
              placeholder="project-name"
              class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
            />
            <.button type="submit">Open</.button>
          </form>
          <p class="mt-2 text-sm text-gray-500">
            Projects are loaded from ~/src/projects/
          </p>
        </.panel>
      </div>
    </div>
    """
  end
end
```

**Step 5: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs`
Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex
git add apps/orchestrator_web/test/orchestrator_web_web/live/project_picker_live_test.exs
git add apps/orchestrator_web/test/support/conn_case.ex
git commit -m "feat: add ProjectPickerLive"
```

---

## Phase 3: Dashboard Foundation

### Task 3.1: Create DashboardLive Shell

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWebWeb.DashboardLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  describe "mount" do
    test "renders dashboard with project name", %{conn: conn} do
      {:ok, view, html} = live(conn, "/projects/test-project")
      assert html =~ "test-project"
      assert html =~ "DAG Progress"
      assert html =~ "Activity"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`
Expected: FAIL with undefined module DashboardLive

**Step 3: Write minimal implementation**

```elixir
defmodule OrchestratorWebWeb.DashboardLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)

    # Subscribe to project events
    if connected?(socket) do
      Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_name}")
    end

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:connection_status, :connecting)
     |> assign(:agents, [])
     |> assign(:activity, [])
     |> assign(:chat_open, false)
     |> assign(:dag_editor_open, false)}
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <%!-- Header --%>
      <header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">│</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
        <div class="flex items-center gap-4">
          <button
            phx-click="toggle_dag_editor"
            class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Edit Pipeline
          </button>
          <button
            phx-click="toggle_chat"
            class="px-4 py-2 text-sm rounded-lg bg-blue-600 hover:bg-blue-700 text-white"
          >
            💬 Chat
          </button>
        </div>
      </header>

      <%!-- Main content --%>
      <main class="flex-1 p-6 space-y-6">
        <%!-- DAG Progress --%>
        <.panel title="DAG Progress">
          <div class="text-gray-400 italic">No active pipeline</div>
        </.panel>

        <%!-- Activity Feed --%>
        <.panel title="Activity">
          <div :if={@activity == []} class="text-gray-400 italic">
            No activity yet
          </div>
          <div :if={@activity != []} class="space-y-2 max-h-96 overflow-y-auto">
            <div :for={event <- @activity} class="text-sm font-mono">
              <span class="text-gray-500">{event.time}</span>
              <span class="text-cyan-400">[{event.agent}]</span>
              <span class="text-gray-300">{event.message}</span>
            </div>
          </div>
        </.panel>
      </main>

      <%!-- Chat slide-out panel --%>
      <div
        :if={@chat_open}
        class="fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col"
      >
        <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
          <h3 class="font-semibold text-gray-100">Chat with Lead</h3>
          <button phx-click="toggle_chat" class="text-gray-400 hover:text-gray-200">✕</button>
        </div>
        <div class="flex-1 p-4 overflow-y-auto">
          <p class="text-gray-400 italic">Chat implementation coming soon...</p>
        </div>
        <div class="p-4 border-t border-gray-700">
          <input
            type="text"
            placeholder="Type a message..."
            class="w-full px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500"
          />
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("toggle_chat", _params, socket) do
    {:noreply, assign(socket, :chat_open, !socket.assigns.chat_open)}
  end

  @impl true
  def handle_event("toggle_dag_editor", _params, socket) do
    {:noreply, assign(socket, :dag_editor_open, !socket.assigns.dag_editor_open)}
  end

  # PubSub handlers
  @impl true
  def handle_info({:sandbox_output, container_id, output}, socket) do
    event = %{
      time: format_time(),
      agent: String.slice(container_id, 0..7),
      message: format_output(output)
    }

    {:noreply, assign(socket, :activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info({:agent_spawned, container}, socket) do
    agent = %{id: container.id, type: to_string(container.type), status: "running"}

    event = %{
      time: format_time(),
      agent: "system",
      message: "Agent spawned: #{container.type}"
    }

    {:noreply,
     socket
     |> assign(:agents, [agent | socket.assigns.agents])
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info({:agent_stopped, container_id}, socket) do
    event = %{
      time: format_time(),
      agent: "system",
      message: "Agent stopped: #{String.slice(container_id, 0..7)}"
    }

    {:noreply,
     socket
     |> assign(:agents, Enum.reject(socket.assigns.agents, &(&1.id == container_id)))
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp format_output(%{"type" => "assistant", "message" => msg}) do
    text = get_in(msg, ["content", Access.at(0), "text"]) || ""
    "Assistant: #{String.slice(text, 0..60)}..."
  end

  defp format_output(%{"type" => "tool_use", "name" => name}) do
    "Tool: #{name}"
  end

  defp format_output(%{"type" => type}) do
    "#{type}"
  end

  defp format_output(_), do: "..."
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git add apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "feat: add DashboardLive shell with activity feed"
```

---

## Phase 4: DAG Management

### Task 4.1: Create DAG Context Module

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web/dag.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web/dag_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWeb.DAGTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.DAG

  @test_project_dir System.tmp_dir!() |> Path.join("orchestrator_dag_test_#{:rand.uniform(100000)}")

  setup do
    File.mkdir_p!(Path.join(@test_project_dir, ".orchestrator/skills"))
    on_exit(fn -> File.rm_rf!(@test_project_dir) end)
    :ok
  end

  describe "load/1" do
    test "returns default DAG when no dag.json exists" do
      dag = DAG.load(@test_project_dir)
      assert dag.nodes == []
      assert dag.edges == []
    end

    test "loads DAG from dag.json" do
      dag_content = %{
        "nodes" => [%{"id" => "test", "skill" => "test.md"}],
        "edges" => [%{"from" => "test", "to" => nil}]
      }
      dag_path = Path.join(@test_project_dir, ".orchestrator/dag.json")
      File.write!(dag_path, Jason.encode!(dag_content))

      dag = DAG.load(@test_project_dir)
      assert length(dag.nodes) == 1
      assert hd(dag.nodes).id == "test"
    end
  end

  describe "save/2" do
    test "writes DAG to dag.json" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "test", skill: "test.md", name: "Test", description: "A test"}],
        edges: [%DAG.Edge{from: "test", to: nil, fan_out: false, fan_in: false}]
      }

      :ok = DAG.save(@test_project_dir, dag)

      dag_path = Path.join(@test_project_dir, ".orchestrator/dag.json")
      assert File.exists?(dag_path)

      loaded = DAG.load(@test_project_dir)
      assert length(loaded.nodes) == 1
    end
  end

  describe "list_items/1" do
    test "returns flat list with fan markers" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "a", skill: "a.md", name: "A", description: "First"},
          %DAG.Node{id: "b", skill: "b.md", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "a", to: "b", fan_out: true},
          %DAG.Edge{from: "b", to: nil, fan_in: true}
        ]
      }

      items = DAG.list_items(dag)
      assert length(items) == 4  # a, fan_out, b, fan_in
      assert Enum.at(items, 0).type == :skill
      assert Enum.at(items, 1).type == :fan_out
      assert Enum.at(items, 2).type == :skill
      assert Enum.at(items, 3).type == :fan_in
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/dag_test.exs`
Expected: FAIL with "module DAG is not available"

**Step 3: Write minimal implementation**

```elixir
defmodule OrchestratorWeb.DAG do
  @moduledoc """
  Manages DAG configuration for skill pipelines.
  """

  defstruct nodes: [], edges: []

  defmodule Node do
    defstruct [:id, :skill, :name, :description]
  end

  defmodule Edge do
    defstruct [:from, :to, fan_out: false, fan_in: false]
  end

  defmodule Item do
    defstruct [:type, :id, :node]
  end

  @orchestrator_dir ".orchestrator"
  @dag_file "dag.json"

  def load(project_path) do
    dag_path = Path.join([project_path, @orchestrator_dir, @dag_file])

    case File.read(dag_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> from_map(data)
          _ -> %__MODULE__{}
        end
      _ ->
        %__MODULE__{}
    end
  end

  def save(project_path, %__MODULE__{} = dag) do
    dir = Path.join(project_path, @orchestrator_dir)
    File.mkdir_p!(dir)

    dag_path = Path.join(dir, @dag_file)
    content = Jason.encode!(to_map(dag), pretty: true)
    File.write!(dag_path, content)
  end

  def list_items(%__MODULE__{nodes: nodes, edges: edges}) do
    # Build ordered list with fan markers inserted
    node_map = Map.new(nodes, &{&1.id, &1})
    edge_map = Map.new(edges, &{&1.from, &1})

    # Find first node (no incoming edge)
    all_tos = MapSet.new(edges, & &1.to)
    first_id = Enum.find(nodes, fn n -> n.id not in all_tos end)

    if first_id do
      build_list(first_id.id, node_map, edge_map, [])
    else
      Enum.map(nodes, fn n -> %Item{type: :skill, id: n.id, node: n} end)
    end
  end

  defp build_list(nil, _node_map, _edge_map, acc), do: Enum.reverse(acc)

  defp build_list(node_id, node_map, edge_map, acc) do
    node = Map.get(node_map, node_id)
    edge = Map.get(edge_map, node_id)

    acc = [%Item{type: :skill, id: node_id, node: node} | acc]

    acc =
      if edge && edge.fan_out do
        [%Item{type: :fan_out, id: "fan_out_#{node_id}", node: nil} | acc]
      else
        acc
      end

    next_id = if edge, do: edge.to, else: nil

    acc =
      if edge && edge.fan_in do
        [%Item{type: :fan_in, id: "fan_in_#{node_id}", node: nil} | acc]
      else
        acc
      end

    build_list(next_id, node_map, edge_map, acc)
  end

  defp from_map(%{"nodes" => nodes, "edges" => edges}) do
    %__MODULE__{
      nodes: Enum.map(nodes, &node_from_map/1),
      edges: Enum.map(edges, &edge_from_map/1)
    }
  end

  defp from_map(_), do: %__MODULE__{}

  defp node_from_map(%{"id" => id, "skill" => skill} = map) do
    %Node{
      id: id,
      skill: skill,
      name: Map.get(map, "name", id),
      description: Map.get(map, "description", "")
    }
  end

  defp edge_from_map(%{"from" => from} = map) do
    %Edge{
      from: from,
      to: Map.get(map, "to"),
      fan_out: Map.get(map, "fan_out", false),
      fan_in: Map.get(map, "fan_in", false)
    }
  end

  defp to_map(%__MODULE__{nodes: nodes, edges: edges}) do
    %{
      "nodes" => Enum.map(nodes, &node_to_map/1),
      "edges" => Enum.map(edges, &edge_to_map/1)
    }
  end

  defp node_to_map(%Node{} = n) do
    %{"id" => n.id, "skill" => n.skill, "name" => n.name, "description" => n.description}
  end

  defp edge_to_map(%Edge{} = e) do
    map = %{"from" => e.from, "to" => e.to}
    map = if e.fan_out, do: Map.put(map, "fan_out", true), else: map
    map = if e.fan_in, do: Map.put(map, "fan_in", true), else: map
    map
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/dag_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web/dag.ex
git add apps/orchestrator_web/test/orchestrator_web/dag_test.exs
git commit -m "feat: add DAG context module"
```

---

### Task 4.2: Create Skills Context Module

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web/skills.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web/skills_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorWeb.SkillsTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.Skills

  @test_project_dir System.tmp_dir!() |> Path.join("orchestrator_skills_test_#{:rand.uniform(100000)}")
  @skills_dir Path.join(@test_project_dir, ".orchestrator/skills")

  setup do
    File.mkdir_p!(@skills_dir)
    on_exit(fn -> File.rm_rf!(@test_project_dir) end)
    :ok
  end

  describe "load/2" do
    test "loads skill from markdown file" do
      content = """
      ---
      name: Test Skill
      description: A test skill for testing
      ---

      # Test Skill

      This is the content.
      """
      File.write!(Path.join(@skills_dir, "test.md"), content)

      skill = Skills.load(@test_project_dir, "test.md")
      assert skill.name == "Test Skill"
      assert skill.description == "A test skill for testing"
      assert skill.content =~ "This is the content"
    end

    test "returns nil for missing skill" do
      assert Skills.load(@test_project_dir, "missing.md") == nil
    end
  end

  describe "save/3" do
    test "writes skill to markdown file" do
      skill = %Skills.Skill{
        filename: "new.md",
        name: "New Skill",
        description: "Brand new",
        content: "# New Skill\n\nContent here."
      }

      :ok = Skills.save(@test_project_dir, "new.md", skill)

      loaded = Skills.load(@test_project_dir, "new.md")
      assert loaded.name == "New Skill"
      assert loaded.content =~ "Content here"
    end
  end

  describe "list/1" do
    test "lists all skills in directory" do
      File.write!(Path.join(@skills_dir, "a.md"), "---\nname: A\ndescription: First\n---\n# A")
      File.write!(Path.join(@skills_dir, "b.md"), "---\nname: B\ndescription: Second\n---\n# B")

      skills = Skills.list(@test_project_dir)
      assert length(skills) == 2
      filenames = Enum.map(skills, & &1.filename) |> Enum.sort()
      assert filenames == ["a.md", "b.md"]
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/skills_test.exs`
Expected: FAIL with "module Skills is not available"

**Step 3: Write minimal implementation**

```elixir
defmodule OrchestratorWeb.Skills do
  @moduledoc """
  Manages skill markdown files.
  """

  defmodule Skill do
    defstruct [:filename, :name, :description, :content]
  end

  @skills_dir ".orchestrator/skills"

  def load(project_path, filename) do
    path = Path.join([project_path, @skills_dir, filename])

    case File.read(path) do
      {:ok, content} -> parse_skill(filename, content)
      _ -> nil
    end
  end

  def save(project_path, filename, %Skill{} = skill) do
    dir = Path.join(project_path, @skills_dir)
    File.mkdir_p!(dir)

    path = Path.join(dir, filename)
    content = format_skill(skill)
    File.write!(path, content)
  end

  def list(project_path) do
    dir = Path.join(project_path, @skills_dir)

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".md"))
        |> Enum.map(&load(project_path, &1))
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  end

  def delete(project_path, filename) do
    path = Path.join([project_path, @skills_dir, filename])
    File.rm(path)
  end

  defp parse_skill(filename, content) do
    case String.split(content, ~r/^---\s*$/m, parts: 3) do
      ["", frontmatter, body] ->
        meta = parse_frontmatter(frontmatter)
        %Skill{
          filename: filename,
          name: Map.get(meta, "name", filename),
          description: Map.get(meta, "description", ""),
          content: String.trim(body)
        }

      _ ->
        %Skill{
          filename: filename,
          name: filename,
          description: "",
          content: String.trim(content)
        }
    end
  end

  defp parse_frontmatter(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn line ->
      case String.split(line, ":", parts: 2) do
        [key, value] -> {String.trim(key), String.trim(value)}
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Map.new()
  end

  defp format_skill(%Skill{name: name, description: description, content: content}) do
    """
    ---
    name: #{name}
    description: #{description}
    ---

    #{content}
    """
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/skills_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web/skills.ex
git add apps/orchestrator_web/test/orchestrator_web/skills_test.exs
git commit -m "feat: add Skills context module"
```

---

### Task 4.3: Create DAG Editor Component

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`

**Step 1: Create DAG editor live component**

```elixir
defmodule OrchestratorWebWeb.Components.DAGEditor do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWeb.{DAG, Skills}

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:items, [])
     |> assign(:editing_skill, nil)
     |> assign(:skill_content, "")}
  end

  @impl true
  def update(%{project_path: project_path} = assigns, socket) do
    dag = DAG.load(project_path)
    items = DAG.list_items(dag)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:dag, dag)
     |> assign(:items, items)}
  end

  @impl true
  def handle_event("add_skill", _params, socket) do
    # Generate unique skill filename
    id = "skill-#{:rand.uniform(100000)}"
    filename = "#{id}.md"

    skill = %Skills.Skill{
      filename: filename,
      name: "New Skill",
      description: "Description here",
      content: "# New Skill\n\nContent here."
    }

    Skills.save(socket.assigns.project_path, filename, skill)

    node = %DAG.Node{id: id, skill: filename, name: "New Skill", description: "Description here"}
    dag = %{socket.assigns.dag | nodes: socket.assigns.dag.nodes ++ [node]}

    # Add edge from last node to new node
    dag = add_edge_to_end(dag, id)

    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("add_fan_out", _params, socket) do
    dag = socket.assigns.dag

    # Find last edge and mark it as fan_out
    edges = case List.last(dag.edges) do
      nil -> []
      edge -> List.replace_at(dag.edges, -1, %{edge | fan_out: true})
    end

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("add_fan_in", _params, socket) do
    dag = socket.assigns.dag

    # Find last edge and mark it as fan_in
    edges = case List.last(dag.edges) do
      nil -> []
      edge -> List.replace_at(dag.edges, -1, %{edge | fan_in: true})
    end

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("edit_skill", %{"id" => id}, socket) do
    node = Enum.find(socket.assigns.dag.nodes, &(&1.id == id))

    if node do
      skill = Skills.load(socket.assigns.project_path, node.skill)
      content = if skill, do: skill.content, else: ""
      {:noreply, assign(socket, editing_skill: node, skill_content: content)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("update_skill_content", %{"content" => content}, socket) do
    {:noreply, assign(socket, skill_content: content)}
  end

  @impl true
  def handle_event("save_skill", _params, socket) do
    node = socket.assigns.editing_skill

    if node do
      skill = Skills.load(socket.assigns.project_path, node.skill) || %Skills.Skill{}
      skill = %{skill | content: socket.assigns.skill_content, filename: node.skill}
      Skills.save(socket.assigns.project_path, node.skill, skill)
    end

    {:noreply, assign(socket, editing_skill: nil, skill_content: "")}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, editing_skill: nil, skill_content: "")}
  end

  @impl true
  def handle_event("delete_item", %{"id" => id}, socket) do
    dag = socket.assigns.dag

    # Remove node
    nodes = Enum.reject(dag.nodes, &(&1.id == id))

    # Remove edges referencing this node
    edges = Enum.reject(dag.edges, &(&1.from == id || &1.to == id))

    dag = %{dag | nodes: nodes, edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("reorder", %{"ids" => ids}, socket) do
    # Rebuild edges based on new order
    dag = socket.assigns.dag
    skill_ids = Enum.filter(ids, &(!String.starts_with?(&1, "fan_")))

    # Keep fan markers on their original edges
    old_fan_outs = MapSet.new(dag.edges |> Enum.filter(& &1.fan_out) |> Enum.map(& &1.from))
    old_fan_ins = MapSet.new(dag.edges |> Enum.filter(& &1.fan_in) |> Enum.map(& &1.from))

    edges =
      skill_ids
      |> Enum.chunk_every(2, 1, [nil])
      |> Enum.map(fn
        [from, to] ->
          %DAG.Edge{
            from: from,
            to: to,
            fan_out: from in old_fan_outs,
            fan_in: from in old_fan_ins
          }
      end)

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  defp add_edge_to_end(dag, new_id) do
    case List.last(dag.edges) do
      nil ->
        %{dag | edges: [%DAG.Edge{from: new_id, to: nil}]}

      last_edge ->
        edges = List.replace_at(dag.edges, -1, %{last_edge | to: new_id})
        edges = edges ++ [%DAG.Edge{from: new_id, to: nil}]
        %{dag | edges: edges}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
      <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-2xl max-h-[80vh] flex flex-col">
        <div class="px-6 py-4 border-b border-gray-700 flex items-center justify-between">
          <h2 class="text-xl font-semibold text-gray-100">Edit Pipeline</h2>
          <button phx-click="close_dag_editor" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>

        <div class="px-6 py-4 border-b border-gray-700 flex gap-2">
          <button
            phx-click="add_skill"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white"
          >
            + Add Skill
          </button>
          <button
            phx-click="add_fan_out"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            + Fan Out
          </button>
          <button
            phx-click="add_fan_in"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            + Fan In
          </button>
        </div>

        <div class="flex-1 overflow-y-auto p-4" id="dag-items" phx-hook="Sortable">
          <div :if={@items == []} class="text-gray-400 italic text-center py-8">
            No skills yet. Add your first skill to get started.
          </div>

          <div :for={item <- @items} class="mb-2" data-id={item.id}>
            <%= if item.type == :skill do %>
              <div class="flex items-center gap-2 p-3 bg-gray-700 rounded-lg border border-gray-600">
                <span class="cursor-move text-gray-500">≡</span>
                <div class="flex-1">
                  <div class="font-medium text-gray-100">{item.node.name}</div>
                  <div class="text-sm text-gray-400">{item.node.description}</div>
                </div>
                <button
                  phx-click="edit_skill"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  class="p-2 text-gray-400 hover:text-gray-200"
                >
                  ✎
                </button>
                <button
                  phx-click="delete_item"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  class="p-2 text-gray-400 hover:text-red-400"
                >
                  🗑
                </button>
              </div>
            <% else %>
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

        <%!-- Skill Editor Modal --%>
        <div :if={@editing_skill} class="absolute inset-0 bg-gray-900/90 flex items-center justify-center">
          <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-xl p-6">
            <h3 class="text-lg font-semibold text-gray-100 mb-4">
              Edit: {@editing_skill.name}
            </h3>
            <textarea
              phx-change="update_skill_content"
              phx-target={@myself}
              name="content"
              rows="15"
              class="w-full px-4 py-3 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 font-mono text-sm focus:outline-none focus:border-blue-500"
            >{@skill_content}</textarea>
            <div class="flex justify-end gap-2 mt-4">
              <button
                phx-click="cancel_edit"
                phx-target={@myself}
                class="px-4 py-2 rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
              >
                Cancel
              </button>
              <button
                phx-click="save_skill"
                phx-target={@myself}
                class="px-4 py-2 rounded bg-blue-600 hover:bg-blue-700 text-white"
              >
                Save
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex
git commit -m "feat: add DAG editor live component"
```

---

### Task 4.4: Add Sortable.js Hook

**Files:**
- Modify: `apps/orchestrator_web/assets/js/app.js`

**Step 1: Add Sortable hook**

```javascript
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import Sortable from "sortablejs"

let Hooks = {}

Hooks.Sortable = {
  mounted() {
    let el = this.el
    let hook = this

    new Sortable(el, {
      animation: 150,
      handle: ".cursor-move",
      ghostClass: "opacity-50",
      onEnd: function(evt) {
        let ids = Array.from(el.children).map(child => child.dataset.id)
        hook.pushEvent("reorder", {ids: ids})
      }
    })
  }
}

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

liveSocket.connect()

window.liveSocket = liveSocket
```

**Step 2: Install sortablejs via npm or CDN**

Create `apps/orchestrator_web/assets/package.json`:

```json
{
  "dependencies": {
    "phoenix": "file:../../deps/phoenix",
    "phoenix_html": "file:../../deps/phoenix_html",
    "phoenix_live_view": "file:../../deps/phoenix_live_view",
    "sortablejs": "^1.15.0"
  }
}
```

**Step 3: Install npm dependencies**

Run: `cd apps/orchestrator_web/assets && npm install`
Expected: node_modules created with sortablejs

**Step 4: Update esbuild config to use node_modules**

Update `config/config.exs` esbuild section:

```elixir
config :esbuild,
  version: "0.24.2",
  orchestrator_web: [
    args: ~w(
      js/app.js
      --bundle
      --target=es2020
      --outdir=../priv/static/js
      --external:/fonts/*
      --external:/images/*
    ),
    cd: Path.expand("apps/orchestrator_web/assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("apps/orchestrator_web/assets/node_modules", __DIR__)}
  ]
```

**Step 5: Commit**

```bash
git add apps/orchestrator_web/assets/
git add config/config.exs
git commit -m "feat: add Sortable.js hook for drag-drop"
```

---

### Task 4.5: Integrate DAG Editor into Dashboard

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Add DAG editor component to dashboard**

Add alias at top:
```elixir
alias OrchestratorWebWeb.Components.DAGEditor
```

Update render to include DAG editor when open:

```elixir
<%!-- DAG Editor Modal --%>
<.live_component
  :if={@dag_editor_open}
  module={DAGEditor}
  id="dag-editor"
  project_path={@project_path}
/>
```

Add handler for closing:
```elixir
@impl true
def handle_event("close_dag_editor", _params, socket) do
  {:noreply, assign(socket, :dag_editor_open, false)}
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat: integrate DAG editor into dashboard"
```

---

## Phase 5: Chat Panel

### Task 5.1: Create Chat Component

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex`

**Step 1: Create chat panel live component**

```elixir
defmodule OrchestratorWebWeb.Components.ChatPanel do
  use OrchestratorWebWeb, :live_component

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:messages, [])
     |> assign(:input, "")
     |> assign(:lead_container_id, nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, assign(socket, assigns)}
  end

  @impl true
  def handle_event("update_input", %{"value" => value}, socket) do
    {:noreply, assign(socket, :input, value)}
  end

  @impl true
  def handle_event("send_message", _params, socket) do
    message = String.trim(socket.assigns.input)

    if message != "" do
      # Add user message to list
      user_msg = %{role: :user, content: message, time: format_time()}
      messages = socket.assigns.messages ++ [user_msg]

      # Send to parent to handle actual sending
      send(self(), {:send_chat, message})

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:input, "")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_chat)
    {:noreply, socket}
  end

  def add_message(socket, role, content) do
    msg = %{role: role, content: content, time: format_time()}
    assign(socket, :messages, socket.assigns.messages ++ [msg])
  end

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col z-40">
      <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
        <h3 class="font-semibold text-gray-100">Chat with Lead</h3>
        <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
          ✕
        </button>
      </div>

      <div class="flex-1 p-4 overflow-y-auto space-y-3" id="chat-messages">
        <div :if={@messages == []} class="text-gray-400 italic text-center py-8">
          Start a conversation with the lead agent
        </div>

        <div :for={msg <- @messages} class={[
          "rounded-lg p-3 max-w-[85%]",
          msg.role == :user && "bg-blue-600 ml-auto",
          msg.role == :lead && "bg-gray-700",
          msg.role == :system && "bg-gray-900 text-gray-400 text-sm text-center mx-auto"
        ]}>
          <div class="text-sm text-gray-400 mb-1">
            {if msg.role == :user, do: "You", else: "Lead"} · {msg.time}
          </div>
          <div class="text-gray-100 whitespace-pre-wrap">{msg.content}</div>
        </div>
      </div>

      <form phx-submit="send_message" phx-target={@myself} class="p-4 border-t border-gray-700">
        <div class="flex gap-2">
          <input
            type="text"
            name="message"
            value={@input}
            phx-change="update_input"
            phx-target={@myself}
            placeholder="Type a message..."
            autocomplete="off"
            class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
          />
          <button
            type="submit"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
          >
            ⏎
          </button>
        </div>
      </form>
    </div>
    """
  end
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex
git commit -m "feat: add chat panel live component"
```

---

### Task 5.2: Integrate Chat into Dashboard with WebSocket

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Update dashboard to use chat component and handle messages**

Add alias:
```elixir
alias OrchestratorWebWeb.Components.ChatPanel
```

Add to assigns in mount:
```elixir
|> assign(:lead_container_id, nil)
|> assign(:chat_messages, [])
```

Replace the chat slide-out section in render with:
```elixir
<.live_component
  :if={@chat_open}
  module={ChatPanel}
  id="chat-panel"
  project_name={@project_name}
/>
```

Add handlers:
```elixir
@impl true
def handle_info({:send_chat, message}, socket) do
  project_name = socket.assigns.project_name
  project_path = socket.assigns.project_path

  socket =
    case socket.assigns.lead_container_id do
      nil ->
        # Spawn new lead agent
        case Orchestrator.SandboxSupervisor.spawn_lead(
               Orchestrator.SandboxSupervisor,
               project_id: project_name,
               codebase_path: project_path,
               initial_message: message,
               env: []
             ) do
          {:ok, container} ->
            assign(socket, :lead_container_id, container.id)

          {:error, _reason} ->
            put_flash(socket, :error, "Failed to spawn lead agent")
        end

      container_id ->
        # Send to existing lead
        case Orchestrator.SandboxSupervisor.send_to_lead(
               Orchestrator.SandboxSupervisor,
               container_id,
               message
             ) do
          :ok ->
            socket

          {:error, :not_found} ->
            # Lead died, spawn new one
            case Orchestrator.SandboxSupervisor.spawn_lead(
                   Orchestrator.SandboxSupervisor,
                   project_id: project_name,
                   codebase_path: project_path,
                   initial_message: message,
                   env: []
                 ) do
              {:ok, container} ->
                assign(socket, :lead_container_id, container.id)

              {:error, _} ->
                put_flash(socket, :error, "Failed to spawn lead agent")
            end
        end
    end

  {:noreply, socket}
end

@impl true
def handle_info(:close_chat, socket) do
  {:noreply, assign(socket, :chat_open, false)}
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat: integrate chat panel with agent spawning"
```

---

## Phase 6: Seed DAG

### Task 6.1: Create Seed Skills and DAG

**Files:**
- Create: `apps/orchestrator_web/priv/seed_skills/brainstorming.md`
- Create: `apps/orchestrator_web/priv/seed_skills/write-plan.md`
- Create: `apps/orchestrator_web/priv/seed_skills/create-beads.md`
- Create: `apps/orchestrator_web/priv/seed_skills/subagent-dev.md`
- Create: `apps/orchestrator_web/priv/seed_skills/code-review.md`
- Create: `apps/orchestrator_web/priv/seed_skills/finish-dev.md`
- Create: `apps/orchestrator_web/priv/seed_dag.json`
- Create: `apps/orchestrator_web/lib/orchestrator_web/seeder.ex`

**Step 1: Create seed skills**

`brainstorming.md`:
```markdown
---
name: Brainstorming
description: Write design document from idea
---

# Brainstorming

Help turn ideas into fully formed designs through collaborative dialogue.

## Process

1. Understand current project context
2. Ask clarifying questions one at a time
3. Explore 2-3 approaches with trade-offs
4. Present design in sections for validation
5. Save design to docs/plans/

## Output

Design document saved to `docs/plans/YYYY-MM-DD-<topic>-design.md`
```

`write-plan.md`:
```markdown
---
name: Write Implementation Plan
description: Create detailed implementation plan from design
---

# Write Implementation Plan

Create comprehensive implementation plans with bite-sized tasks.

## Process

1. Read the design document
2. Break into phases and tasks
3. Each task: failing test → implement → verify → commit
4. Include exact file paths and code

## Output

Implementation plan saved to `docs/plans/YYYY-MM-DD-<feature>-implementation.md`
```

`create-beads.md`:
```markdown
---
name: Create Beads
description: Break plan into parallelizable bead units
---

# Create Beads

Parse implementation plan and create bead files for parallel execution.

## Process

1. Read the implementation plan
2. Identify independent task groups
3. Create .beads/*.md files for each group
4. Define dependencies between beads

## Output

Bead files in `.beads/` directory
```

`subagent-dev.md`:
```markdown
---
name: Subagent Development
description: Execute bead with TDD approach
---

# Subagent Development

Execute a single bead using test-driven development.

## Process

1. Read bead requirements
2. Write failing test
3. Implement minimal code
4. Verify test passes
5. Commit changes

## Output

Implemented feature with passing tests
```

`code-review.md`:
```markdown
---
name: Code Review
description: Review implementation for quality
---

# Code Review

Review implementation against spec and quality standards.

## Checklist

- [ ] Meets spec requirements
- [ ] No extra/missing features
- [ ] Tests pass
- [ ] Code is clean and maintainable
- [ ] No security issues

## Output

Approval or feedback for fixes
```

`finish-dev.md`:
```markdown
---
name: Finish Development
description: Complete development branch
---

# Finish Development

Complete the development work for a bead.

## Process

1. Verify all tests pass
2. Run linters/formatters
3. Create final commit
4. Mark bead as complete

## Output

Completed bead ready for integration
```

**Step 2: Create seed DAG JSON**

`seed_dag.json`:
```json
{
  "nodes": [
    {"id": "brainstorming", "skill": "brainstorming.md", "name": "Brainstorming", "description": "Write design document from idea"},
    {"id": "write-plan", "skill": "write-plan.md", "name": "Write Implementation Plan", "description": "Create detailed implementation plan from design"},
    {"id": "create-beads", "skill": "create-beads.md", "name": "Create Beads", "description": "Break plan into parallelizable bead units"},
    {"id": "subagent-dev", "skill": "subagent-dev.md", "name": "Subagent Development", "description": "Execute bead with TDD approach"},
    {"id": "code-review", "skill": "code-review.md", "name": "Code Review", "description": "Review implementation for quality"},
    {"id": "finish-dev", "skill": "finish-dev.md", "name": "Finish Development", "description": "Complete development branch"}
  ],
  "edges": [
    {"from": "brainstorming", "to": "write-plan"},
    {"from": "write-plan", "to": "create-beads"},
    {"from": "create-beads", "to": "subagent-dev", "fan_out": true},
    {"from": "subagent-dev", "to": "code-review"},
    {"from": "code-review", "to": "finish-dev"},
    {"from": "finish-dev", "to": null, "fan_in": true}
  ]
}
```

**Step 3: Create seeder module**

```elixir
defmodule OrchestratorWeb.Seeder do
  @moduledoc """
  Seeds a project with default DAG and skills.
  """

  @seed_dir "priv/seed_skills"
  @seed_dag "priv/seed_dag.json"

  def seed(project_path) do
    orchestrator_dir = Path.join(project_path, ".orchestrator")
    skills_dir = Path.join(orchestrator_dir, "skills")

    File.mkdir_p!(skills_dir)

    # Copy seed skills
    seed_skills_path = Application.app_dir(:orchestrator_web, @seed_dir)

    if File.dir?(seed_skills_path) do
      File.ls!(seed_skills_path)
      |> Enum.each(fn file ->
        src = Path.join(seed_skills_path, file)
        dst = Path.join(skills_dir, file)

        unless File.exists?(dst) do
          File.cp!(src, dst)
        end
      end)
    end

    # Copy seed DAG if none exists
    dag_path = Path.join(orchestrator_dir, "dag.json")

    unless File.exists?(dag_path) do
      seed_dag_path = Application.app_dir(:orchestrator_web, @seed_dag)

      if File.exists?(seed_dag_path) do
        File.cp!(seed_dag_path, dag_path)
      end
    end

    :ok
  end

  def seeded?(project_path) do
    dag_path = Path.join([project_path, ".orchestrator", "dag.json"])
    File.exists?(dag_path)
  end
end
```

**Step 4: Auto-seed on dashboard mount**

Update `DashboardLive.mount/3` to seed if needed:

```elixir
def mount(%{"project_name" => project_name}, _session, socket) do
  project_path = get_project_path(project_name)

  # Seed if needed
  unless OrchestratorWeb.Seeder.seeded?(project_path) do
    OrchestratorWeb.Seeder.seed(project_path)
  end

  # ... rest of mount
end
```

**Step 5: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 6: Commit**

```bash
git add apps/orchestrator_web/priv/seed_skills/
git add apps/orchestrator_web/priv/seed_dag.json
git add apps/orchestrator_web/lib/orchestrator_web/seeder.ex
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat: add seed DAG and skills based on superpowers"
```

---

## Phase 7: Testing & Polish

### Task 7.1: Manual Testing Checklist

**Step 1: Start the server**

Run: `mix phx.server`
Expected: Server starts on http://localhost:4002

**Step 2: Test project picker**

- [ ] Navigate to http://localhost:4002
- [ ] See "Orchestrator" title
- [ ] Recent projects show (if any)
- [ ] Can type project name and open
- [ ] Navigates to dashboard

**Step 3: Test dashboard**

- [ ] Shows project name in header
- [ ] DAG Progress panel visible
- [ ] Activity feed visible
- [ ] Chat button works

**Step 4: Test DAG editor**

- [ ] "Edit Pipeline" opens modal
- [ ] Seed skills are listed
- [ ] Can drag to reorder
- [ ] Can edit skill content
- [ ] Can add new skill
- [ ] Can delete skill
- [ ] Fan-out/fan-in markers show

**Step 5: Test chat**

- [ ] Chat panel slides out
- [ ] Can type message
- [ ] Message sends to agent
- [ ] Agent responses appear
- [ ] Panel closes with X

**Step 6: Commit any fixes**

```bash
git add -A
git commit -m "fix: polish based on manual testing"
```

---

## Summary

This plan builds the web UI in 7 phases:

1. **LiveView & Tailwind Setup** - Dependencies, layouts, components, routing
2. **Project Picker** - Recent projects context, picker LiveView
3. **Dashboard Foundation** - Dashboard shell with activity feed
4. **DAG Management** - DAG and Skills contexts, DAG editor component
5. **Chat Panel** - Chat component with agent integration
6. **Seed DAG** - Default superpowers-based pipeline
7. **Testing & Polish** - Manual verification

**Key files created:**
- `apps/orchestrator_web/lib/orchestrator_web/recent_projects.ex`
- `apps/orchestrator_web/lib/orchestrator_web/dag.ex`
- `apps/orchestrator_web/lib/orchestrator_web/skills.ex`
- `apps/orchestrator_web/lib/orchestrator_web/seeder.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/live/project_picker_live.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/chat_panel.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/components/core_components.ex`
- `apps/orchestrator_web/lib/orchestrator_web_web/components/layouts.ex`
- `apps/orchestrator_web/assets/js/app.js`
- `apps/orchestrator_web/assets/css/app.css`
