# Ratatouille TUI Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a new `Tui` application using Ratatouille as a parallel implementation, completely separate from the existing `orchestrator_tui` app.

**Architecture:** Create a brand-new umbrella app called `tui` with its own module namespace (`Tui`). This is entirely separate from `orchestrator_tui` - different directory, different modules, different entry point. Ratatouille provides built-in `panel`, `row`, `column`, and `viewport` components that handle layout and scrolling correctly.

**Tech Stack:** Ratatouille ~0.5, ex_termbox (dependency of ratatouille), websocket_client, jason

**Important:** This is a BRAND NEW app, not a modification of `orchestrator_tui`. The existing term_ui app remains completely untouched.

---

## Phase 1: Setup & Minimal App

### Task 1.1: Create New Umbrella App

**Files:**
- Create: `apps/tui/mix.exs`
- Create: `apps/tui/lib/tui.ex`

**Step 1: Create new app directory structure**

```bash
mkdir -p apps/tui/lib/tui
```

**Step 2: Create mix.exs**

```elixir
# apps/tui/mix.exs
defmodule Tui.MixProject do
  use Mix.Project

  def project do
    [
      app: :tui,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:ratatouille, "~> 0.5"},
      {:websocket_client, "~> 1.5"},
      {:jason, "~> 1.4"},
      {:phoenix_pubsub, "~> 2.1"},
      {:orchestrator, in_umbrella: true}
    ]
  end
end
```

**Step 3: Create main module**

```elixir
# apps/tui/lib/tui.ex
defmodule Tui do
  @moduledoc """
  Ratatouille-based TUI for the Orchestrator.
  """

  def main(args \\ []) do
    project_path = List.first(args)

    Ratatouille.run(Tui.App,
      quit_events: [{:ch, ?q}],
      init: %{project_path: project_path}
    )
  end
end
```

**Step 4: Fetch dependencies**

Run: `mix deps.get`
Expected: Ratatouille and ex_termbox downloaded

**Step 5: Compile**

Run: `mix compile`
Expected: Compilation succeeds

**Step 6: Commit**

```bash
git add apps/tui
git commit -m "chore: create new tui umbrella app with ratatouille"
```

---

### Task 1.2: Create Minimal Ratatouille App Shell

**Files:**
- Create: `apps/tui/lib/tui/app.ex`

**Step 1: Create minimal app module**

```elixir
defmodule Tui.App do
  @moduledoc """
  Main TUI application using Ratatouille.
  """

  @behaviour Ratatouille.App

  import Ratatouille.View
  import Ratatouille.Constants, only: [key: 1]

  alias Ratatouille.Runtime.Subscription

  @arrow_up key(:arrow_up)
  @arrow_down key(:arrow_down)
  @enter key(:enter)
  @tab key(:tab)
  @esc key(:esc)
  @page_up key(:pgup)
  @page_down key(:pgdn)

  defstruct [
    :screen,
    :terminal_height,
    :terminal_width
  ]

  @impl true
  def init(_context) do
    %__MODULE__{
      screen: :test,
      terminal_height: 24,
      terminal_width: 80
    }
  end

  @impl true
  def update(model, msg) do
    case msg do
      {:event, %{ch: ?q}} ->
        # Quit
        model

      {:resize, %{h: h, w: w}} ->
        %{model | terminal_height: h, terminal_width: w}

      _ ->
        model
    end
  end

  @impl true
  def render(model) do
    view do
      row do
        column(size: 12) do
          panel(title: "Orchestrator TUI", height: :fill) do
            label(content: "Press 'q' to quit")
            label(content: "Screen: #{model.screen}")
            label(content: "Size: #{model.terminal_width}x#{model.terminal_height}")
          end
        end
      end
    end
  end

  @impl true
  def subscribe(_model) do
    Subscription.interval(1000, :tick)
  end
end
```

**Step 2: Verify compilation**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Test manually**

Run: `cd apps/tui && mix run -e "Tui.main()"`
Expected: Ratatouille TUI launches showing "Orchestrator TUI" panel, 'q' quits

**Step 4: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: add minimal ratatouille app shell"
```

---

## Phase 2: Project Selector Screen

### Task 2.1: Create Recent Projects Module

**Files:**
- Create: `apps/tui/lib/tui/recent_projects.ex`

**Step 1: Create recent projects module**

```elixir
defmodule Tui.RecentProjects do
  @moduledoc """
  Manages recent project history.
  """

  @config_dir Path.expand("~/.config/orchestrator")
  @recent_file Path.join(@config_dir, "recent.json")

  def list do
    case File.read(@recent_file) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, projects} -> Enum.map(projects, &to_struct/1)
          _ -> []
        end
      _ -> []
    end
  end

  def add(path) do
    projects = list()
    new_project = %{path: Path.expand(path), timestamp: DateTime.utc_now() |> DateTime.to_iso8601()}

    updated = [new_project | Enum.reject(projects, &(&1.path == new_project.path))]
              |> Enum.take(20)

    File.mkdir_p!(@config_dir)
    File.write!(@recent_file, Jason.encode!(Enum.map(updated, &to_map/1)))
    :ok
  end

  defp to_struct(%{"path" => path, "timestamp" => ts}), do: %{path: path, timestamp: ts}
  defp to_struct(%{path: path, timestamp: ts}), do: %{path: path, timestamp: ts}
  defp to_struct(_), do: nil

  defp to_map(%{path: path, timestamp: ts}), do: %{"path" => path, "timestamp" => ts}
end
```

**Step 2: Compile and verify**

Run: `mix compile`
Expected: Compiles without errors

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/recent_projects.ex
git commit -m "feat: add recent projects module"
```

---

### Task 2.2: Add Project Selector State

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Add selector state fields to struct**

```elixir
defstruct [
  :screen,
  :project_path,
  :terminal_height,
  :terminal_width,
  # Project selector state
  :recent_projects,
  :selected_index,
  :input_mode,
  :input_buffer,
  :error
]
```

**Step 2: Update init to load recent projects**

```elixir
@impl true
def init(context) do
  project_path = context[:project_path]
  recent = Tui.RecentProjects.list()

  if project_path do
    init_dashboard(project_path)
  else
    %__MODULE__{
      screen: :project_selector,
      project_path: nil,
      terminal_height: 24,
      terminal_width: 80,
      recent_projects: recent,
      selected_index: 0,
      input_mode: false,
      input_buffer: "",
      error: nil
    }
  end
end

defp init_dashboard(project_path) do
  %__MODULE__{
    screen: :dashboard,
    project_path: project_path,
    terminal_height: 24,
    terminal_width: 80,
    recent_projects: [],
    selected_index: 0,
    input_mode: false,
    input_buffer: "",
    error: nil
  }
end
```

**Step 3: Compile and verify**

Run: `mix compile`
Expected: Compiles without errors

**Step 4: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: add project selector state fields"
```

---

### Task 2.3: Implement Project Selector Rendering

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Add render dispatch**

```elixir
@impl true
def render(model) do
  case model.screen do
    :project_selector -> render_project_selector(model)
    :dashboard -> render_dashboard(model)
    :chat -> render_chat(model)
  end
end
```

**Step 2: Add project selector render function**

```elixir
defp render_project_selector(model) do
  view do
    row do
      column(size: 12) do
        panel(title: "Orchestrator TUI - Select Project", height: :fill) do
          label(content: "")
          label(content: "  Select a project:", attributes: [:bold])
          label(content: "")

          if model.recent_projects == [] do
            label(content: "  (no recent projects)")
          else
            viewport(offset_y: max(0, model.selected_index - 5)) do
              for {project, idx} <- Enum.with_index(model.recent_projects) do
                if idx == model.selected_index and not model.input_mode do
                  label(
                    content: "> #{project.path}",
                    attributes: [:bold],
                    color: :green
                  )
                else
                  label(content: "  #{project.path}")
                end
              end
            end
          end

          label(content: "")

          if model.input_mode do
            label(content: "  Enter path:", color: :yellow)
            label(content: "  > #{model.input_buffer}_", color: :green)
          else
            label(content: "  [n] New path...", color: :cyan)
          end

          if model.error do
            label(content: "")
            label(content: "  Error: #{model.error}", color: :red)
          end
        end
      end
    end

    bar do
      label(content: render_selector_footer(model), color: :cyan)
    end
  end
end

defp render_selector_footer(model) do
  if model.input_mode do
    "Enter:submit  Tab:complete  Esc:cancel"
  else
    "j/k:navigate  Enter:select  n:new path  q:quit"
  end
end
```

**Step 3: Add placeholder dashboard/chat renders**

```elixir
defp render_dashboard(model) do
  view do
    panel(title: "Dashboard - #{model.project_path}", height: :fill) do
      label(content: "Dashboard placeholder")
    end
  end
end

defp render_chat(model) do
  view do
    panel(title: "Chat", height: :fill) do
      label(content: "Chat placeholder")
    end
  end
end
```

**Step 4: Test manually**

Run: `cd apps/tui && mix run -e "Tui.main()"`
Expected: Shows project selector with recent projects list

**Step 5: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement project selector rendering"
```

---

### Task 2.4: Implement Project Selector Navigation

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Add navigation event handling**

```elixir
@impl true
def update(model, msg) do
  case model.screen do
    :project_selector -> update_project_selector(model, msg)
    :dashboard -> update_dashboard(model, msg)
    :chat -> update_chat(model, msg)
  end
end

defp update_project_selector(model, msg) do
  case msg do
    # Navigation
    {:event, %{ch: ?j}} ->
      move_selection(model, :down)

    {:event, %{ch: ?k}} ->
      move_selection(model, :up)

    {:event, %{key: @arrow_down}} ->
      move_selection(model, :down)

    {:event, %{key: @arrow_up}} ->
      move_selection(model, :up)

    # Selection
    {:event, %{key: @enter}} when not model.input_mode ->
      select_project(model)

    # New path mode
    {:event, %{ch: ?n}} when not model.input_mode ->
      %{model | input_mode: true, input_buffer: "", error: nil}

    # Cancel input
    {:event, %{key: @esc}} when model.input_mode ->
      %{model | input_mode: false, input_buffer: ""}

    # Submit path
    {:event, %{key: @enter}} when model.input_mode ->
      submit_path(model)

    # Backspace in input
    {:event, %{key: key}} when model.input_mode and key in [127, 263] ->
      %{model | input_buffer: String.slice(model.input_buffer, 0..-2//1)}

    # Character input
    {:event, %{ch: ch}} when model.input_mode and ch > 0 ->
      %{model | input_buffer: model.input_buffer <> <<ch::utf8>>}

    # Resize
    {:resize, %{h: h, w: w}} ->
      %{model | terminal_height: h, terminal_width: w}

    _ ->
      model
  end
end

defp move_selection(model, :down) do
  max_idx = max(0, length(model.recent_projects) - 1)
  %{model | selected_index: min(model.selected_index + 1, max_idx)}
end

defp move_selection(model, :up) do
  %{model | selected_index: max(model.selected_index - 1, 0)}
end

defp select_project(model) do
  case Enum.at(model.recent_projects, model.selected_index) do
    nil -> model
    project ->
      Tui.RecentProjects.add(project.path)
      transition_to_dashboard(model, project.path)
  end
end

defp submit_path(model) do
  path = String.trim(model.input_buffer)
  expanded = Path.expand(path)

  if path != "" and File.dir?(expanded) do
    Tui.RecentProjects.add(expanded)
    transition_to_dashboard(model, expanded)
  else
    %{model | error: "Invalid directory path"}
  end
end

defp transition_to_dashboard(model, project_path) do
  %{model |
    screen: :dashboard,
    project_path: project_path,
    input_mode: false,
    input_buffer: ""
  }
end
```

**Step 2: Add placeholder update functions**

```elixir
defp update_dashboard(model, msg) do
  case msg do
    {:resize, %{h: h, w: w}} ->
      %{model | terminal_height: h, terminal_width: w}

    _ ->
      model
  end
end

defp update_chat(model, msg) do
  case msg do
    {:resize, %{h: h, w: w}} ->
      %{model | terminal_height: h, terminal_width: w}

    _ ->
      model
  end
end
```

**Step 3: Test manually**

Run: `cd apps/tui && mix run -e "Tui.main()"`
Expected: Can navigate with j/k, select with Enter, enter new path with 'n'

**Step 4: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement project selector navigation"
```

---

## Phase 3: Dashboard Screen

### Task 3.1: Create Connection Module

**Files:**
- Create: `apps/tui/lib/tui/connection.ex`

**Step 1: Create connection module**

```elixir
defmodule Tui.Connection do
  @moduledoc """
  WebSocket connection to the Orchestrator backend.
  """

  use GenServer
  require Logger

  @ws_url "ws://localhost:4000/tui/websocket"

  defstruct [:app_pid, :ws_pid, :project_path, :status]

  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def connect(project_path) do
    GenServer.cast(__MODULE__, {:connect, project_path})
  end

  def send_chat(message) do
    GenServer.cast(__MODULE__, {:send_chat, message})
  end

  def set_app_pid(pid) do
    GenServer.call(__MODULE__, {:set_app_pid, pid})
  end

  # Server callbacks

  @impl true
  def init(_opts) do
    {:ok, %__MODULE__{status: :disconnected}}
  end

  @impl true
  def handle_call({:set_app_pid, pid}, _from, state) do
    {:reply, :ok, %{state | app_pid: pid}}
  end

  @impl true
  def handle_cast({:connect, project_path}, state) do
    notify(state.app_pid, {:connection_status, :connecting})

    case :websocket_client.start_link(
      String.to_charlist(@ws_url),
      __MODULE__.Handler,
      %{app_pid: state.app_pid, project_path: project_path}
    ) do
      {:ok, pid} ->
        {:noreply, %{state | ws_pid: pid, project_path: project_path, status: :connected}}

      {:error, reason} ->
        Logger.error("WebSocket connection failed: #{inspect(reason)}")
        notify(state.app_pid, {:connection_status, :disconnected})
        {:noreply, %{state | status: :disconnected}}
    end
  end

  @impl true
  def handle_cast({:send_chat, message}, state) do
    if state.ws_pid do
      msg = Jason.encode!(%{
        "topic" => "project:#{state.project_path}",
        "event" => "chat_message",
        "payload" => %{"content" => message},
        "ref" => make_ref() |> inspect()
      })
      :websocket_client.send(state.ws_pid, {:text, msg})
    end
    {:noreply, state}
  end

  defp notify(nil, _msg), do: :ok
  defp notify(pid, msg), do: send(pid, msg)
end
```

**Step 2: Create WebSocket handler**

```elixir
defmodule Tui.Connection.Handler do
  @moduledoc false
  @behaviour :websocket_client

  require Logger

  @impl true
  def init(state) do
    {:once, state}
  end

  @impl true
  def onconnect(_req, state) do
    Logger.info("WebSocket connected")
    send(state.app_pid, {:connection_status, :connected})

    # Join project channel
    join_msg = Jason.encode!(%{
      "topic" => "project:#{state.project_path}",
      "event" => "phx_join",
      "payload" => %{},
      "ref" => "1"
    })
    {:reply, {:text, join_msg}, state}
  end

  @impl true
  def ondisconnect(reason, state) do
    Logger.warning("WebSocket disconnected: #{inspect(reason)}")
    send(state.app_pid, {:connection_status, :disconnected})
    {:reconnect, state}
  end

  @impl true
  def websocket_handle({:text, msg}, _conn, state) do
    case Jason.decode(msg) do
      {:ok, %{"event" => "phx_reply", "payload" => %{"response" => response}}} ->
        if response["agents"] do
          send(state.app_pid, {:initial_state, response})
        end

      {:ok, %{"event" => "agent_spawned", "payload" => agent}} ->
        send(state.app_pid, {:agent_spawned, agent})

      {:ok, %{"event" => "agent_stopped", "payload" => payload}} ->
        send(state.app_pid, {:agent_stopped, payload})

      {:ok, %{"event" => "sandbox_output", "payload" => output}} ->
        send(state.app_pid, {:agent_output, output})

      {:ok, %{"event" => "chat_response", "payload" => %{"content" => content}}} ->
        send(state.app_pid, {:chat_response, content})

      _ ->
        :ok
    end
    {:ok, state}
  end

  @impl true
  def websocket_handle(_other, _conn, state), do: {:ok, state}

  @impl true
  def websocket_info(_info, _conn, state), do: {:ok, state}

  @impl true
  def websocket_terminate(_reason, _conn, _state), do: :ok
end
```

**Step 3: Compile and verify**

Run: `mix compile`
Expected: Compiles without errors

**Step 4: Commit**

```bash
git add apps/tui/lib/tui/connection.ex
git commit -m "feat: add websocket connection module"
```

---

### Task 3.2: Add Dashboard State Fields

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Extend struct with dashboard fields**

```elixir
defstruct [
  :screen,
  :project_path,
  :terminal_height,
  :terminal_width,
  # Project selector state
  :recent_projects,
  :selected_index,
  :input_mode,
  :input_buffer,
  :error,
  # Dashboard state
  :connection_status,
  :active_panel,
  :agents,
  :beads,
  :selected_agent,
  :selected_bead,
  :agents_scroll,
  :beads_scroll,
  :detail_scroll
]
```

**Step 2: Update transition_to_dashboard**

```elixir
defp transition_to_dashboard(model, project_path) do
  # Start connection
  Tui.Connection.set_app_pid(self())
  Tui.Connection.connect(project_path)

  %{model |
    screen: :dashboard,
    project_path: project_path,
    input_mode: false,
    input_buffer: "",
    connection_status: :connecting,
    active_panel: :agents,
    agents: [],
    beads: [],
    selected_agent: 0,
    selected_bead: 0,
    agents_scroll: 0,
    beads_scroll: 0,
    detail_scroll: 0
  }
end
```

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: add dashboard state fields"
```

---

### Task 3.3: Implement Dashboard Two-Panel Layout

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Implement dashboard render**

```elixir
defp render_dashboard(model) do
  status_text = case model.connection_status do
    :connected -> "[connected]"
    :disconnected -> "[disconnected]"
    :connecting -> "[connecting...]"
  end

  project_name = Path.basename(model.project_path || "")

  view do
    # Header bar
    bar do
      label(
        content: "Orchestrator TUI    #{status_text} project: #{project_name}",
        color: :cyan,
        attributes: [:bold]
      )
    end

    row do
      # Left column - Agents (40%)
      column(size: 5) do
        panel(
          title: panel_title("Agents", model.active_panel == :agents),
          height: :fill,
          color: if(model.active_panel == :agents, do: :green, else: :white)
        ) do
          render_agents_list(model)
        end
      end

      # Right column - Detail (60%)
      column(size: 7) do
        panel(
          title: panel_title("Detail", model.active_panel == :detail),
          height: :fill,
          color: if(model.active_panel == :detail, do: :magenta, else: :white)
        ) do
          render_detail_panel(model)
        end
      end
    end

    # Footer bar
    bar do
      label(
        content: "c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  PgUp/PgDn:scroll  q:quit",
        color: :cyan
      )
    end
  end
end

defp panel_title(name, is_active) do
  if is_active, do: "#{name} *", else: name
end

defp render_agents_list(model) do
  if model.agents == [] do
    label(content: "(no agents)")
  else
    viewport(offset_y: model.agents_scroll) do
      for {agent, idx} <- Enum.with_index(model.agents) do
        prefix = if idx == model.selected_agent and model.active_panel == :agents, do: "> ", else: "  "
        type = agent[:type] || agent["type"] || ""
        name = agent[:container_id] || agent["container_id"] || agent[:id] || agent["id"] || "unknown"
        content = "#{prefix}#{type} #{name}"

        if idx == model.selected_agent and model.active_panel == :agents do
          label(content: content, color: :green, attributes: [:bold])
        else
          label(content: content)
        end
      end
    end
  end
end

defp render_detail_panel(model) do
  cond do
    model.active_panel == :agents and model.selected_agent != nil ->
      case Enum.at(model.agents, model.selected_agent) do
        nil -> label(content: "No agent selected")
        agent -> render_agent_detail(agent)
      end

    true ->
      label(content: "Select an agent to view details")
  end
end

defp render_agent_detail(agent) do
  viewport do
    label(content: "Agent Details", attributes: [:bold])
    label(content: "")
    label(content: "ID: #{agent[:id] || agent["id"] || "N/A"}")
    label(content: "Type: #{agent[:type] || agent["type"] || "N/A"}")
    label(content: "Status: #{agent[:status] || agent["status"] || "N/A"}")
    label(content: "Container: #{agent[:container_id] || agent["container_id"] || "N/A"}")
  end
end
```

**Step 2: Compile and test**

Run: `mix compile && cd apps/tui && mix run -e "Tui.main()"`
Expected: Dashboard renders with two panels

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement dashboard two-panel layout"
```

---

### Task 3.4: Implement Dashboard Navigation

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Implement dashboard update**

```elixir
@panels [:agents, :detail]

defp update_dashboard(model, msg) do
  case msg do
    # Panel cycling
    {:event, %{key: @tab}} ->
      cycle_panel(model)

    # Navigation
    {:event, %{ch: ?j}} ->
      navigate_in_panel(model, :down)

    {:event, %{ch: ?k}} ->
      navigate_in_panel(model, :up)

    {:event, %{key: @arrow_down}} ->
      navigate_in_panel(model, :down)

    {:event, %{key: @arrow_up}} ->
      navigate_in_panel(model, :up)

    # Scrolling
    {:event, %{key: @page_up}} ->
      scroll_panel(model, :up)

    {:event, %{key: @page_down}} ->
      scroll_panel(model, :down)

    # Enter chat
    {:event, %{ch: ?c}} ->
      %{model | screen: :chat}

    # Connection messages
    {:connection_status, status} ->
      %{model | connection_status: status}

    {:initial_state, data} ->
      agents = Map.get(data, "agents", [])
      beads = Map.get(data, "beads", [])
      %{model | agents: agents, beads: beads}

    {:agent_spawned, agent} ->
      %{model | agents: model.agents ++ [agent]}

    {:agent_stopped, %{"agent_id" => id}} ->
      agents = Enum.reject(model.agents, &(&1["id"] == id || &1[:id] == id))
      %{model | agents: agents}

    # Resize
    {:resize, %{h: h, w: w}} ->
      %{model | terminal_height: h, terminal_width: w}

    _ ->
      model
  end
end

defp cycle_panel(model) do
  current_idx = Enum.find_index(@panels, &(&1 == model.active_panel)) || 0
  next_idx = rem(current_idx + 1, length(@panels))
  %{model | active_panel: Enum.at(@panels, next_idx)}
end

defp navigate_in_panel(model, direction) do
  case model.active_panel do
    :agents ->
      max_idx = max(0, length(model.agents) - 1)
      new_idx = case direction do
        :down -> min(model.selected_agent + 1, max_idx)
        :up -> max(model.selected_agent - 1, 0)
      end
      %{model | selected_agent: new_idx}

    _ ->
      model
  end
end

defp scroll_panel(model, direction) do
  scroll_amount = 5
  case model.active_panel do
    :agents ->
      new_scroll = case direction do
        :up -> max(0, model.agents_scroll - scroll_amount)
        :down -> model.agents_scroll + scroll_amount
      end
      %{model | agents_scroll: new_scroll}

    :detail ->
      new_scroll = case direction do
        :up -> max(0, model.detail_scroll - scroll_amount)
        :down -> model.detail_scroll + scroll_amount
      end
      %{model | detail_scroll: new_scroll}

    _ ->
      model
  end
end
```

**Step 2: Test navigation**

Run: `cd apps/tui && mix run -e "Tui.main()"`
Expected: Tab cycles panels, j/k navigates, PageUp/Down scrolls

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement dashboard navigation"
```

---

## Phase 4: Chat Screen

### Task 4.1: Add Chat State Fields

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Extend struct with chat fields**

```elixir
defstruct [
  # ... existing fields ...
  # Chat state
  :conversation,
  :activity_log,
  :chat_input,
  :chat_focus,
  :conversation_scroll,
  :activity_scroll,
  :input_history,
  :history_index
]
```

**Step 2: Initialize chat fields in transition_to_dashboard**

Add to transition_to_dashboard:
```elixir
conversation: [],
activity_log: [],
chat_input: "",
chat_focus: :input,
conversation_scroll: 0,
activity_scroll: 0,
input_history: [],
history_index: nil
```

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: add chat state fields"
```

---

### Task 4.2: Implement Chat Rendering

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Implement chat render**

```elixir
defp render_chat(model) do
  project_name = Path.basename(model.project_path || "")

  view do
    # Header
    bar do
      label(
        content: "Chat: lead    [#{model.connection_status}] project: #{project_name}",
        color: :cyan,
        attributes: [:bold]
      )
    end

    row do
      # Conversation panel (70%)
      column(size: 8) do
        panel(
          title: panel_title("Conversation", model.chat_focus == :conversation),
          height: :fill
        ) do
          viewport(offset_y: model.conversation_scroll) do
            for msg <- model.conversation do
              render_message(msg)
            end
          end
        end
      end

      # Activity panel (30%)
      column(size: 4) do
        panel(
          title: panel_title("Activity", model.chat_focus == :activity),
          height: :fill
        ) do
          viewport(offset_y: model.activity_scroll) do
            for activity <- model.activity_log do
              label(content: "#{activity.action}: #{activity.detail}", color: :yellow)
            end
          end
        end
      end
    end

    # Input area
    bar do
      label(content: "> #{model.chat_input}_", color: :green)
    end

    bar do
      label(content: "Enter:send  Esc:dashboard  Tab:focus  PgUp/PgDn:scroll", color: :cyan)
    end
  end
end

defp render_message(%{role: :user, content: content}) do
  label(content: "You: #{content}", color: :green)
end

defp render_message(%{role: :lead, content: content}) do
  label(content: "Lead: #{content}")
end

defp render_message(%{role: :agent, content: content}) do
  label(content: "Agent: #{content}", color: :cyan)
end

defp render_message(_), do: label(content: "")
```

**Step 2: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement chat rendering"
```

---

### Task 4.3: Implement Chat Input and Navigation

**Files:**
- Modify: `apps/tui/lib/tui/app.ex`

**Step 1: Implement chat update**

```elixir
@chat_focuses [:input, :conversation, :activity]

defp update_chat(model, msg) do
  case msg do
    # Exit chat
    {:event, %{key: @esc}} ->
      %{model | screen: :dashboard}

    # Focus cycling
    {:event, %{key: @tab}} ->
      cycle_chat_focus(model)

    # Send message
    {:event, %{key: @enter}} when model.chat_focus == :input ->
      send_chat_message(model)

    # Character input
    {:event, %{ch: ch}} when model.chat_focus == :input and ch > 0 ->
      %{model | chat_input: model.chat_input <> <<ch::utf8>>}

    # Backspace
    {:event, %{key: key}} when model.chat_focus == :input and key in [127, 263] ->
      %{model | chat_input: String.slice(model.chat_input, 0..-2//1)}

    # History navigation
    {:event, %{key: @arrow_up}} when model.chat_focus == :input ->
      navigate_history(model, :up)

    {:event, %{key: @arrow_down}} when model.chat_focus == :input ->
      navigate_history(model, :down)

    # Scrolling in panels
    {:event, %{key: @page_up}} ->
      scroll_chat_panel(model, :up)

    {:event, %{key: @page_down}} ->
      scroll_chat_panel(model, :down)

    # Connection messages
    {:chat_response, content} ->
      new_msg = %{role: :lead, content: content}
      %{model | conversation: model.conversation ++ [new_msg]}

    {:agent_output, output} ->
      activity = parse_agent_output(output)
      %{model | activity_log: model.activity_log ++ [activity]}

    # Resize
    {:resize, %{h: h, w: w}} ->
      %{model | terminal_height: h, terminal_width: w}

    _ ->
      model
  end
end

defp cycle_chat_focus(model) do
  current_idx = Enum.find_index(@chat_focuses, &(&1 == model.chat_focus)) || 0
  next_idx = rem(current_idx + 1, length(@chat_focuses))
  %{model | chat_focus: Enum.at(@chat_focuses, next_idx)}
end

defp send_chat_message(model) do
  message = String.trim(model.chat_input)

  if message != "" do
    Tui.Connection.send_chat(message)
    new_msg = %{role: :user, content: message}
    new_history = [message | model.input_history] |> Enum.take(50)

    %{model |
      conversation: model.conversation ++ [new_msg],
      chat_input: "",
      input_history: new_history,
      history_index: nil
    }
  else
    model
  end
end

defp navigate_history(model, direction) do
  history_len = length(model.input_history)

  if history_len == 0 do
    model
  else
    new_idx = case {direction, model.history_index} do
      {:up, nil} -> 0
      {:up, idx} -> min(idx + 1, history_len - 1)
      {:down, nil} -> nil
      {:down, 0} -> nil
      {:down, idx} -> idx - 1
    end

    new_input = case new_idx do
      nil -> ""
      idx -> Enum.at(model.input_history, idx, "")
    end

    %{model | history_index: new_idx, chat_input: new_input}
  end
end

defp scroll_chat_panel(model, direction) do
  scroll_amount = 5

  case model.chat_focus do
    :conversation ->
      new_scroll = case direction do
        :up -> max(0, model.conversation_scroll - scroll_amount)
        :down -> model.conversation_scroll + scroll_amount
      end
      %{model | conversation_scroll: new_scroll}

    :activity ->
      new_scroll = case direction do
        :up -> max(0, model.activity_scroll - scroll_amount)
        :down -> model.activity_scroll + scroll_amount
      end
      %{model | activity_scroll: new_scroll}

    _ ->
      model
  end
end

defp parse_agent_output(%{"output" => output}) do
  case output do
    %{"type" => "assistant", "message" => msg} ->
      text = get_in(msg, ["content", Access.at(0), "text"]) || ""
      %{action: "Assistant", detail: String.slice(text, 0, 50)}

    %{"type" => "tool_use", "name" => name} ->
      %{action: "Tool", detail: name}

    %{"type" => "result", "result" => result} ->
      %{action: "Result", detail: String.slice(to_string(result), 0, 50)}

    _ ->
      %{action: "Output", detail: "..."}
  end
end

defp parse_agent_output(_), do: %{action: "Output", detail: "..."}
```

**Step 2: Test chat functionality**

Run: `cd apps/tui && mix run -e "Tui.main()"`
Expected: Can enter chat with 'c', type messages, navigate history

**Step 3: Commit**

```bash
git add apps/tui/lib/tui/app.ex
git commit -m "feat: implement chat input and navigation"
```

---

## Phase 5: Application Startup

### Task 5.1: Add Application Module

**Files:**
- Create: `apps/tui/lib/tui/application.ex`
- Modify: `apps/tui/mix.exs`

**Step 1: Create application module**

```elixir
defmodule Tui.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Tui.Connection
    ]

    opts = [strategy: :one_for_one, name: Tui.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 2: Update mix.exs to use application**

```elixir
def application do
  [
    extra_applications: [:logger],
    mod: {Tui.Application, []}
  ]
end
```

**Step 3: Compile and verify**

Run: `mix compile`
Expected: Compiles without errors

**Step 4: Commit**

```bash
git add apps/tui/lib/tui/application.ex apps/tui/mix.exs
git commit -m "feat: add application module with connection supervisor"
```

---

## Phase 6: Testing & Verification

### Task 6.1: Final Testing and Verification

**Step 1: Verify compilation**

Run: `mix compile`
Expected: Both apps compile without errors

**Step 2: Test Tui implementation**

Run: `cd apps/tui && mix run -e "Tui.main()"`

Test checklist:
- [ ] Project selector shows recent projects
- [ ] Can navigate with j/k
- [ ] Can select project with Enter
- [ ] Can enter new path with 'n'
- [ ] Dashboard shows after selection
- [ ] Can tab between panels
- [ ] Can enter chat with 'c'
- [ ] Can send messages
- [ ] Can exit chat with Esc
- [ ] Can quit with 'q'

**Step 3: Verify original orchestrator_tui still works**

Run: `cd apps/orchestrator_tui && mix run -e "OrchestratorTui.main()"`
Expected: Original term_ui app still functions

**Step 4: Commit**

```bash
git add -A
git commit -m "feat: complete tui parallel implementation"
```

---

## Summary

This plan builds a **BRAND NEW** `Tui` umbrella app alongside the existing `orchestrator_tui` app in 6 phases:

1. **Setup** - Create new `apps/tui` with ratatouille dependency
2. **Project Selector** - Recent projects, rendering, navigation
3. **Dashboard** - Two-panel layout (Agents + Detail), connection, navigation
4. **Chat** - Two-panel layout (Conversation + Activity), input, history
5. **Application** - Supervisor and startup configuration
6. **Testing** - Verify both implementations work

**Directory Structure:**
```
apps/
  orchestrator_tui/   # Original term_ui app (untouched)
    lib/
      orchestrator_tui/
        app.ex
        ...
  tui/                # NEW Ratatouille app
    lib/
      tui.ex
      tui/
        app.ex
        connection.ex
        recent_projects.ex
        application.ex
```

**Key points:**
- Completely separate app: `tui` vs `orchestrator_tui`
- Different module namespace: `Tui` vs `OrchestratorTui`
- No shared files - the original term_ui app remains 100% untouched
- Easy comparison and eventual decision on which to keep

**Running the implementations:**
```bash
# Original term_ui version
cd apps/orchestrator_tui && mix run -e "OrchestratorTui.main()"

# New Ratatouille version
cd apps/tui && mix run -e "Tui.main()"
```

Sources:
- [Ratatouille GitHub](https://github.com/ndreynolds/ratatouille)
- [Writing TUI with Ratatouille - DEV Community](https://dev.to/katafrakt/writing-tui-with-ratatouille-337g)
