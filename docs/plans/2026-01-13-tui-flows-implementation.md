# TUI Flows Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Implement project selection, chat mode, and backend integration for the Orchestrator TUI.

**Architecture:** The TUI has three screens (project selector, dashboard, chat) managed by a top-level mode state. The Connection GenServer handles WebSocket communication with Phoenix channels. Recent projects are persisted to ~/.config/orchestrator/recent.json.

**Tech Stack:** Elixir, term_ui (Elm Architecture), Phoenix Channels, Jason for JSON.

**Reference:** `docs/plans/2026-01-13-tui-flows-design.md`

---

## Phase 1: CLI Arguments & Recent Projects Storage

### Task 1.1: Parse CLI Arguments in run_tui.exs

**Files:**
- Modify: `run_tui.exs`

**Step 1: Update run script to parse args**

```elixir
# Run the Orchestrator TUI
# Usage: mix run run_tui.exs [path]

path = case System.argv() do
  [path | _] -> path
  [] -> nil
end

OrchestratorTui.start(project_path: path)
```

**Step 2: Verify it works**

Run: `mix run run_tui.exs /tmp/test-project`
Expected: TUI starts (will fail to connect, that's OK for now)

**Step 3: Commit**

```bash
git add run_tui.exs
git commit -m "feat: parse CLI path argument in run_tui.exs"
```

---

### Task 1.2: Create RecentProjects Module

**Files:**
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/recent_projects.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui/recent_projects_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorTui.RecentProjectsTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.RecentProjects

  @test_path "/tmp/orchestrator_test_recent_#{System.unique_integer([:positive])}.json"

  setup do
    on_exit(fn -> File.rm(@test_path) end)
    %{path: @test_path}
  end

  describe "list/1" do
    test "returns empty list when file doesn't exist", %{path: path} do
      assert [] == RecentProjects.list(path)
    end

    test "returns recent projects sorted by last_opened", %{path: path} do
      RecentProjects.add("/project/a", path)
      RecentProjects.add("/project/b", path)

      [first, second] = RecentProjects.list(path)
      assert first.path == "/project/b"
      assert second.path == "/project/a"
    end
  end

  describe "add/2" do
    test "adds a new project", %{path: path} do
      assert :ok = RecentProjects.add("/my/project", path)
      assert [%{path: "/my/project"}] = RecentProjects.list(path)
    end

    test "moves existing project to top", %{path: path} do
      RecentProjects.add("/project/a", path)
      RecentProjects.add("/project/b", path)
      RecentProjects.add("/project/a", path)

      [first | _] = RecentProjects.list(path)
      assert first.path == "/project/a"
    end

    test "limits to max_recent entries", %{path: path} do
      for i <- 1..15 do
        RecentProjects.add("/project/#{i}", path)
      end

      projects = RecentProjects.list(path)
      assert length(projects) == 10
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/recent_projects_test.exs`
Expected: FAIL - module not found

**Step 3: Write implementation**

```elixir
defmodule OrchestratorTui.RecentProjects do
  @moduledoc """
  Manages recent projects list stored in ~/.config/orchestrator/recent.json
  """

  @default_path "~/.config/orchestrator/recent.json"
  @max_recent 10

  @type project :: %{path: String.t(), last_opened: String.t()}

  @doc """
  Returns the default storage path.
  """
  @spec default_path() :: String.t()
  def default_path, do: Path.expand(@default_path)

  @doc """
  Lists recent projects, most recent first.
  """
  @spec list(String.t()) :: [project()]
  def list(path \\ default_path()) do
    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, %{"recent" => recent}} ->
            recent
            |> Enum.map(&atomize_keys/1)
            |> Enum.sort_by(& &1.last_opened, :desc)
          _ -> []
        end
      {:error, _} -> []
    end
  end

  @doc """
  Adds a project to the recent list.
  """
  @spec add(String.t(), String.t()) :: :ok | {:error, term()}
  def add(project_path, storage_path \\ default_path()) do
    projects = list(storage_path)

    now = DateTime.utc_now() |> DateTime.to_iso8601()
    new_entry = %{path: project_path, last_opened: now}

    updated =
      [new_entry | Enum.reject(projects, &(&1.path == project_path))]
      |> Enum.take(@max_recent)

    content = Jason.encode!(%{"recent" => updated, "max_recent" => @max_recent}, pretty: true)

    storage_path |> Path.dirname() |> File.mkdir_p!()
    File.write(storage_path, content)
  end

  defp atomize_keys(map) do
    Map.new(map, fn {k, v} -> {String.to_atom(k), v} end)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/recent_projects_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/recent_projects.ex
git add apps/orchestrator_tui/test/orchestrator_tui/recent_projects_test.exs
git commit -m "feat: add RecentProjects module for storing project history"
```

---

## Phase 2: Project Selector Screen

### Task 2.1: Create ProjectSelector Component

**Files:**
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex`
- Test: `apps/orchestrator_tui/test/orchestrator_tui/screens/project_selector_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule OrchestratorTui.Screens.ProjectSelectorTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.Screens.ProjectSelector

  describe "init/1" do
    test "initializes with recent projects" do
      recent = [
        %{path: "/project/a", last_opened: "2026-01-13T10:00:00Z"},
        %{path: "/project/b", last_opened: "2026-01-12T10:00:00Z"}
      ]

      state = ProjectSelector.init(recent: recent)

      assert state.recent == recent
      assert state.selected == 0
      assert state.input_mode == false
      assert state.input_buffer == ""
    end
  end

  describe "update/2" do
    test "navigates down" do
      state = ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}])
      {new_state, _} = ProjectSelector.update(:navigate_down, state)
      assert new_state.selected == 1
    end

    test "navigates up" do
      state = %{ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}]) | selected: 1}
      {new_state, _} = ProjectSelector.update(:navigate_up, state)
      assert new_state.selected == 0
    end

    test "select returns project_selected effect" do
      state = ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}])
      {_state, effects} = ProjectSelector.update(:select, state)
      assert {:project_selected, "/a"} in effects
    end

    test "entering input mode" do
      state = ProjectSelector.init(recent: [])
      {new_state, _} = ProjectSelector.update(:new_path, state)
      assert new_state.input_mode == true
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/screens/project_selector_test.exs`
Expected: FAIL - module not found

**Step 3: Write implementation**

```elixir
defmodule OrchestratorTui.Screens.ProjectSelector do
  @moduledoc """
  Project selector screen shown on startup when no path provided.
  """

  alias TermUI.Renderer.Style

  import TermUI.Elm, only: [text: 2, stack: 2]

  defstruct [:recent, :selected, :input_mode, :input_buffer, :error]

  def init(opts) do
    %__MODULE__{
      recent: Keyword.get(opts, :recent, []),
      selected: 0,
      input_mode: false,
      input_buffer: "",
      error: nil
    }
  end

  def update(:navigate_down, state) do
    max_idx = max(0, length(state.recent) - 1)
    new_selected = min(state.selected + 1, max_idx)
    {%{state | selected: new_selected}, []}
  end

  def update(:navigate_up, state) do
    new_selected = max(state.selected - 1, 0)
    {%{state | selected: new_selected}, []}
  end

  def update(:select, state) do
    case Enum.at(state.recent, state.selected) do
      nil -> {state, []}
      project -> {state, [{:project_selected, project.path}]}
    end
  end

  def update(:new_path, state) do
    {%{state | input_mode: true, input_buffer: ""}, []}
  end

  def update(:cancel_input, state) do
    {%{state | input_mode: false, input_buffer: ""}, []}
  end

  def update({:input_char, char}, state) do
    {%{state | input_buffer: state.input_buffer <> char}, []}
  end

  def update(:backspace, state) do
    new_buffer = String.slice(state.input_buffer, 0..-2//1)
    {%{state | input_buffer: new_buffer}, []}
  end

  def update(:submit_path, state) do
    path = String.trim(state.input_buffer)
    if path != "" do
      {%{state | input_mode: false}, [{:project_selected, path}]}
    else
      {state, []}
    end
  end

  def update(_msg, state), do: {state, []}

  def view(state) do
    stack(:vertical, [
      text("Orchestrator TUI", Style.new(fg: :cyan, attrs: [:bold])),
      text(String.duplicate("-", 60), Style.new(fg: :blue)),
      text("", nil),
      text("  Select a project:", Style.new(attrs: [:bold])),
      text("", nil),
      render_recent_list(state),
      text("", nil),
      render_new_path_option(state),
      text("", nil),
      render_error(state),
      text(String.duplicate("-", 60), Style.new(fg: :blue)),
      render_footer(state)
    ])
  end

  defp render_recent_list(state) do
    if state.recent == [] do
      text("  (no recent projects)", Style.new(fg: :white))
    else
      items =
        state.recent
        |> Enum.with_index()
        |> Enum.map(fn {project, idx} ->
          prefix = if idx == state.selected and not state.input_mode, do: "> ", else: "  "
          style = if idx == state.selected and not state.input_mode,
                    do: Style.new(fg: :green),
                    else: Style.new(fg: :white)
          text("#{prefix}#{project.path}", style)
        end)

      stack(:vertical, items)
    end
  end

  defp render_new_path_option(state) do
    if state.input_mode do
      stack(:vertical, [
        text("  Enter path:", Style.new(fg: :yellow)),
        text("  > #{state.input_buffer}_", Style.new(fg: :green))
      ])
    else
      text("  [n] New path...", Style.new(fg: :cyan))
    end
  end

  defp render_error(%{error: nil}), do: text("", nil)
  defp render_error(%{error: error}) do
    text("  Error: #{error}", Style.new(fg: :red))
  end

  defp render_footer(state) do
    if state.input_mode do
      text("Enter:submit  Esc:cancel", Style.new(fg: :cyan))
    else
      text("j/k:navigate  Enter:select  n:new path  q:quit", Style.new(fg: :cyan))
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_tui/test/orchestrator_tui/screens/project_selector_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex
git add apps/orchestrator_tui/test/orchestrator_tui/screens/project_selector_test.exs
git commit -m "feat: add ProjectSelector screen component"
```

---

## Phase 3: App Mode Management

### Task 3.1: Refactor App to Support Multiple Screens

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`
- Modify: `apps/orchestrator_tui/test/orchestrator_tui_test.exs`

**Step 1: Update App state to include screen mode**

Add to the App struct and init:

```elixir
# In defstruct, add:
:screen,           # :project_selector | :dashboard | :chat
:project_path,
:connection_status,

# In init/1, update to:
def init(opts) do
  project_path = Keyword.get(opts, :project_path)

  if project_path do
    # Go straight to dashboard if path provided
    init_dashboard(project_path)
  else
    # Show project selector
    init_project_selector()
  end
end

defp init_project_selector do
  recent = OrchestratorTui.RecentProjects.list()
  %__MODULE__{
    screen: :project_selector,
    project_path: nil,
    connection_status: :disconnected,
    selector_state: OrchestratorTui.Screens.ProjectSelector.init(recent: recent),
    # Keep existing fields with defaults
    active_panel: :agents,
    agents: [],
    beads: [],
    selected_agent: nil,
    selected_bead: nil,
    input_mode: false,
    input_buffer: ""
  }
end

defp init_dashboard(project_path) do
  %__MODULE__{
    screen: :dashboard,
    project_path: project_path,
    connection_status: :connecting,
    selector_state: nil,
    active_panel: :agents,
    agents: [],
    beads: [],
    selected_agent: nil,
    selected_bead: nil,
    input_mode: false,
    input_buffer: ""
  }
end
```

**Step 2: Update view/1 to dispatch to correct screen**

```elixir
@impl true
def view(state) do
  case state.screen do
    :project_selector ->
      OrchestratorTui.Screens.ProjectSelector.view(state.selector_state)
    :dashboard ->
      render_dashboard(state)
    :chat ->
      render_chat(state)
  end
end

# Rename existing view logic to render_dashboard
defp render_dashboard(state) do
  # ... existing view code ...
end
```

**Step 3: Update event_to_msg to handle screen context**

```elixir
@impl true
def event_to_msg(event, state) do
  case state.screen do
    :project_selector -> project_selector_event_to_msg(event, state)
    :dashboard -> dashboard_event_to_msg(event, state)
    :chat -> chat_event_to_msg(event, state)
  end
end

defp project_selector_event_to_msg(%Key{key: "q"}, _state), do: {:msg, :quit}
defp project_selector_event_to_msg(%Key{key: "j"}, _state), do: {:msg, {:selector, :navigate_down}}
defp project_selector_event_to_msg(%Key{key: :down}, _state), do: {:msg, {:selector, :navigate_down}}
defp project_selector_event_to_msg(%Key{key: "k"}, _state), do: {:msg, {:selector, :navigate_up}}
defp project_selector_event_to_msg(%Key{key: :up}, _state), do: {:msg, {:selector, :navigate_up}}
defp project_selector_event_to_msg(%Key{key: :enter}, %{selector_state: %{input_mode: true}}), do: {:msg, {:selector, :submit_path}}
defp project_selector_event_to_msg(%Key{key: :enter}, _state), do: {:msg, {:selector, :select}}
defp project_selector_event_to_msg(%Key{key: "n"}, %{selector_state: %{input_mode: false}}), do: {:msg, {:selector, :new_path}}
defp project_selector_event_to_msg(%Key{key: :escape}, _state), do: {:msg, {:selector, :cancel_input}}
defp project_selector_event_to_msg(%Key{key: :backspace}, %{selector_state: %{input_mode: true}}), do: {:msg, {:selector, :backspace}}
defp project_selector_event_to_msg(%Key{key: char}, %{selector_state: %{input_mode: true}}) when is_binary(char) and byte_size(char) == 1 do
  {:msg, {:selector, {:input_char, char}}}
end
defp project_selector_event_to_msg(_event, _state), do: :ignore

# Rename existing event handlers
defp dashboard_event_to_msg(%Key{key: "q"}, %{input_mode: false}), do: {:msg, :quit}
# ... rest of existing handlers with dashboard_ prefix
```

**Step 4: Update update/2 to handle selector messages**

```elixir
def update({:selector, msg}, state) do
  {new_selector_state, effects} = OrchestratorTui.Screens.ProjectSelector.update(msg, state.selector_state)

  state = %{state | selector_state: new_selector_state}

  # Handle effects from selector
  Enum.reduce(effects, {state, []}, fn
    {:project_selected, path}, {s, effs} ->
      # Transition to dashboard
      new_state = %{s |
        screen: :dashboard,
        project_path: path,
        connection_status: :connecting
      }
      OrchestratorTui.RecentProjects.add(path)
      {new_state, effs}
    _, acc -> acc
  end)
end
```

**Step 5: Update tests**

```elixir
# Update existing tests to account for screen state
test "initializes with project selector when no path" do
  state = App.init([])
  assert state.screen == :project_selector
end

test "initializes with dashboard when path provided" do
  state = App.init(project_path: "/tmp/test")
  assert state.screen == :dashboard
  assert state.project_path == "/tmp/test"
end
```

**Step 6: Run tests**

Run: `mix test apps/orchestrator_tui/`
Expected: PASS

**Step 7: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git add apps/orchestrator_tui/test/orchestrator_tui_test.exs
git commit -m "feat: refactor App to support multiple screens"
```

---

## Phase 4: Dashboard Enhancements

### Task 4.1: Add Status Bar to Dashboard

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`

**Step 1: Update render_dashboard to include status bar**

```elixir
defp render_dashboard(state) do
  stack(:vertical, [
    # Header with status bar
    render_header(state),
    text(String.duplicate("-", 60), Style.new(fg: :blue)),

    # Main content area
    stack(:horizontal, [
      stack(:vertical, [
        render_agents_panel(state),
        text("", nil),
        render_beads_panel(state)
      ]),
      text("  ", nil),
      render_detail_panel(state)
    ]),

    # Footer
    text("", nil),
    text(String.duplicate("-", 60), Style.new(fg: :blue)),
    render_dashboard_footer(state)
  ])
end

defp render_header(state) do
  status = case state.connection_status do
    :connected -> text("[connected]", Style.new(fg: :green))
    :disconnected -> text("[disconnected]", Style.new(fg: :red))
    :connecting -> text("[connecting...]", Style.new(fg: :yellow))
  end

  project_name = if state.project_path do
    Path.basename(state.project_path)
  else
    "no project"
  end

  stack(:horizontal, [
    text("Orchestrator TUI", Style.new(fg: :cyan, attrs: [:bold])),
    text("              ", nil),
    status,
    text(" project: #{project_name}", Style.new(fg: :white))
  ])
end

defp render_dashboard_footer(state) do
  text("c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  q:quit", Style.new(fg: :cyan))
end
```

**Step 2: Add dashboard key handlers for new actions**

```elixir
defp dashboard_event_to_msg(%Key{key: "c"}, _state), do: {:msg, :enter_chat}
defp dashboard_event_to_msg(%Key{key: "s"}, _state), do: {:msg, :start_swarm}
defp dashboard_event_to_msg(%Key{key: "x"}, _state), do: {:msg, :stop_selected}
defp dashboard_event_to_msg(%Key{key: "r"}, _state), do: {:msg, :refresh_beads}
```

**Step 3: Add update handlers for new actions**

```elixir
def update(:enter_chat, state) do
  {%{state | screen: :chat}, []}
end

def update(:start_swarm, state) do
  # Will send to backend later
  {state, []}
end

def update(:stop_selected, state) do
  # Will send to backend later
  {state, []}
end

def update(:refresh_beads, state) do
  # Will send to backend later
  {state, []}
end
```

**Step 4: Run tests**

Run: `mix test apps/orchestrator_tui/`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat: add status bar and action keys to dashboard"
```

---

## Phase 5: Chat Mode Screen

### Task 5.1: Create Chat Screen

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`

**Step 1: Add chat-related fields to state**

```elixir
# Add to defstruct:
:conversation,     # [{role: :user | :lead, content: String.t()}]
:chat_input,       # String.t()
:input_history,    # [String.t()]
:history_index,    # integer | nil
:activity_log,     # [%{action: String.t(), detail: String.t(), expanded: boolean()}]
:chat_focus,       # :input | :activity

# Update init_dashboard to include:
conversation: [],
chat_input: "",
input_history: [],
history_index: nil,
activity_log: [],
chat_focus: :input,
```

**Step 2: Implement render_chat**

```elixir
defp render_chat(state) do
  stack(:vertical, [
    # Header
    render_chat_header(state),
    text(String.duplicate("-", 60), Style.new(fg: :blue)),

    # Main content - conversation and activity side by side
    stack(:horizontal, [
      render_conversation_panel(state),
      text(" | ", Style.new(fg: :blue)),
      render_activity_panel(state)
    ]),

    # Input line
    text(String.duplicate("-", 60), Style.new(fg: :blue)),
    render_chat_input(state),

    # Footer
    render_chat_footer()
  ])
end

defp render_chat_header(state) do
  status = case state.connection_status do
    :connected -> text("[connected]", Style.new(fg: :green))
    :disconnected -> text("[disconnected]", Style.new(fg: :red))
    :connecting -> text("[connecting...]", Style.new(fg: :yellow))
  end

  project_name = Path.basename(state.project_path || "")

  stack(:horizontal, [
    text("Chat: lead", Style.new(fg: :cyan, attrs: [:bold])),
    text("                    ", nil),
    status,
    text(" project: #{project_name}", Style.new(fg: :white))
  ])
end

defp render_conversation_panel(state) do
  messages =
    state.conversation
    |> Enum.map(fn msg ->
      case msg.role do
        :user -> text("You: #{msg.content}", Style.new(fg: :green))
        :lead -> text("Lead: #{msg.content}", Style.new(fg: :white))
      end
    end)

  content = if messages == [] do
    [text("(no messages yet)", Style.new(fg: :white))]
  else
    messages
  end

  stack(:vertical, [
    text("Conversation", Style.new(fg: :cyan, attrs: [:bold])),
    text("", nil)
    | content
  ])
end

defp render_activity_panel(state) do
  activities =
    state.activity_log
    |> Enum.map(fn activity ->
      prefix = if activity.expanded, do: "▼ ", else: "▶ "
      lines = [text("#{prefix}#{activity.action}", Style.new(fg: :yellow))]

      if activity.expanded and activity.detail do
        lines ++ [text("  #{activity.detail}", Style.new(fg: :white))]
      else
        lines
      end
    end)
    |> List.flatten()

  content = if activities == [] do
    [text("(no activity)", Style.new(fg: :white))]
  else
    activities
  end

  stack(:vertical, [
    text("Agent Activity", Style.new(fg: :cyan, attrs: [:bold])),
    text("", nil)
    | content
  ])
end

defp render_chat_input(state) do
  text("> #{state.chat_input}_", Style.new(fg: :green))
end

defp render_chat_footer do
  text("Enter:send  Esc:dashboard  Tab:focus  ↑/↓:history", Style.new(fg: :cyan))
end
```

**Step 3: Add chat event handlers**

```elixir
defp chat_event_to_msg(%Key{key: :escape}, _state), do: {:msg, :exit_chat}
defp chat_event_to_msg(%Key{key: :tab}, _state), do: {:msg, :toggle_chat_focus}
defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :input}), do: {:msg, :send_chat_message}
defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :activity}), do: {:msg, :toggle_activity_expand}
defp chat_event_to_msg(%Key{key: :up}, %{chat_focus: :input}), do: {:msg, :history_prev}
defp chat_event_to_msg(%Key{key: :down}, %{chat_focus: :input}), do: {:msg, :history_next}
defp chat_event_to_msg(%Key{key: :backspace}, %{chat_focus: :input}), do: {:msg, :chat_backspace}
defp chat_event_to_msg(%Key{key: char}, %{chat_focus: :input}) when is_binary(char) and byte_size(char) == 1 do
  {:msg, {:chat_input, char}}
end
defp chat_event_to_msg(_event, _state), do: :ignore
```

**Step 4: Add chat update handlers**

```elixir
def update(:exit_chat, state) do
  {%{state | screen: :dashboard}, []}
end

def update(:toggle_chat_focus, state) do
  new_focus = if state.chat_focus == :input, do: :activity, else: :input
  {%{state | chat_focus: new_focus}, []}
end

def update({:chat_input, char}, state) do
  {%{state | chat_input: state.chat_input <> char}, []}
end

def update(:chat_backspace, state) do
  new_input = String.slice(state.chat_input, 0..-2//1)
  {%{state | chat_input: new_input}, []}
end

def update(:send_chat_message, state) do
  message = String.trim(state.chat_input)
  if message != "" do
    new_conversation = state.conversation ++ [%{role: :user, content: message}]
    new_history = [message | state.input_history] |> Enum.take(50)
    new_state = %{state |
      conversation: new_conversation,
      chat_input: "",
      input_history: new_history,
      history_index: nil
    }
    # Will send to backend later via effect
    {new_state, [{:send_chat, message}]}
  else
    {state, []}
  end
end

def update(:history_prev, state) do
  case state.history_index do
    nil ->
      if state.input_history != [] do
        msg = hd(state.input_history)
        {%{state | chat_input: msg, history_index: 0}, []}
      else
        {state, []}
      end
    idx ->
      new_idx = min(idx + 1, length(state.input_history) - 1)
      msg = Enum.at(state.input_history, new_idx)
      {%{state | chat_input: msg, history_index: new_idx}, []}
  end
end

def update(:history_next, state) do
  case state.history_index do
    nil -> {state, []}
    0 -> {%{state | chat_input: "", history_index: nil}, []}
    idx ->
      new_idx = idx - 1
      msg = Enum.at(state.input_history, new_idx)
      {%{state | chat_input: msg, history_index: new_idx}, []}
  end
end
```

**Step 5: Run tests**

Run: `mix test apps/orchestrator_tui/`
Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat: add chat mode screen with conversation and activity panels"
```

---

## Phase 6: Backend Channel Integration

### Task 6.1: Update ProjectChannel to Handle TUI Events

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/channels/project_channel_test.exs`

**Step 1: Add handlers for TUI events**

```elixir
defmodule OrchestratorWebWeb.ProjectChannel do
  use OrchestratorWebWeb, :channel

  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.BeadsWatcher

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    # TODO: Validate project exists
    socket = assign(socket, :project_id, project_id)

    # Send initial state
    send(self(), :send_initial_state)

    {:ok, socket}
  end

  @impl true
  def handle_info(:send_initial_state, socket) do
    # TODO: Get real beads and agents
    push(socket, "initial_state", %{
      beads: [],
      agents: []
    })
    {:noreply, socket}
  end

  @impl true
  def handle_in("chat_message", %{"message" => message}, socket) do
    project_id = socket.assigns.project_id

    # TODO: Route to lead agent
    # For now, just echo back
    push(socket, "chat_response", %{
      "content" => "Echo: #{message}"
    })

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("start_swarm", _payload, socket) do
    project_id = socket.assigns.project_id

    # TODO: Trigger swarm start via SandboxSupervisor
    push(socket, "swarm_started", %{})

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("stop_agent", %{"agent_id" => agent_id}, socket) do
    # TODO: Stop via SandboxSupervisor
    push(socket, "agent_stopped", %{"agent_id" => agent_id})

    {:reply, :ok, socket}
  end
end
```

**Step 2: Run tests**

Run: `mix test apps/orchestrator_web/`
Expected: PASS (existing tests should still pass)

**Step 3: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/channels/project_channel.ex
git commit -m "feat: add TUI event handlers to ProjectChannel"
```

---

### Task 6.2: Wire Up TUI Connection to Backend

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex`

**Step 1: Update Connection to actually connect**

```elixir
defmodule OrchestratorTui.Connection do
  use GenServer
  require Logger

  alias OrchestratorTui.WsClient

  defstruct [:socket, :project_id, :app_pid, :connected, :ws_pid]

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def connect(project_path) do
    GenServer.cast(__MODULE__, {:connect, project_path})
  end

  def send_chat(message) do
    GenServer.cast(__MODULE__, {:send_chat, message})
  end

  def start_swarm do
    GenServer.cast(__MODULE__, :start_swarm)
  end

  def stop_agent(agent_id) do
    GenServer.cast(__MODULE__, {:stop_agent, agent_id})
  end

  @impl true
  def init(opts) do
    app_pid = Keyword.get(opts, :app_pid)

    state = %__MODULE__{
      app_pid: app_pid,
      connected: false
    }

    {:ok, state}
  end

  @impl true
  def handle_cast({:connect, project_path}, state) do
    project_id = Path.basename(project_path)

    # Notify app we're connecting
    if state.app_pid do
      send(state.app_pid, {:connection_status, :connecting})
    end

    # TODO: Actually establish WebSocket connection
    # For now, simulate connection
    Process.send_after(self(), :connection_established, 500)

    {:noreply, %{state | project_id: project_id}}
  end

  @impl true
  def handle_cast({:send_chat, message}, state) do
    if state.connected do
      # TODO: Send via WebSocket
      Logger.debug("Sending chat: #{message}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast(:start_swarm, state) do
    if state.connected do
      Logger.debug("Starting swarm")
    end
    {:noreply, state}
  end

  @impl true
  def handle_cast({:stop_agent, agent_id}, state) do
    if state.connected do
      Logger.debug("Stopping agent: #{agent_id}")
    end
    {:noreply, state}
  end

  @impl true
  def handle_info(:connection_established, state) do
    if state.app_pid do
      send(state.app_pid, {:connection_status, :connected})
    end
    {:noreply, %{state | connected: true}}
  end

  @impl true
  def handle_info({:websocket_message, raw}, state) do
    case WsClient.decode_message(raw) do
      {:ok, msg} -> handle_channel_message(msg, state)
      {:error, _} -> {:noreply, state}
    end
  end

  defp handle_channel_message(%{event: "initial_state", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:initial_state, payload})
    end
    {:noreply, state}
  end

  defp handle_channel_message(%{event: "chat_response", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:chat_response, payload["content"]})
    end
    {:noreply, state}
  end

  defp handle_channel_message(%{event: "agent_output", payload: payload}, state) do
    if state.app_pid do
      send(state.app_pid, {:agent_output, payload})
    end
    {:noreply, state}
  end

  defp handle_channel_message(_msg, state) do
    {:noreply, state}
  end
end
```

**Step 2: Update App to handle connection messages**

```elixir
# Add to update/2:

def update({:connection_status, status}, state) do
  {%{state | connection_status: status}, []}
end

def update({:initial_state, %{"beads" => beads, "agents" => agents}}, state) do
  {%{state | beads: beads, agents: agents}, []}
end

def update({:chat_response, content}, state) do
  new_conversation = state.conversation ++ [%{role: :lead, content: content}]
  {%{state | conversation: new_conversation}, []}
end

def update({:agent_output, payload}, state) do
  activity = %{
    action: payload["action"] || "Unknown action",
    detail: payload["detail"],
    expanded: false
  }
  new_log = state.activity_log ++ [activity]
  {%{state | activity_log: new_log}, []}
end
```

**Step 3: Start connection when entering dashboard**

```elixir
# Update the selector effect handler:
Enum.reduce(effects, {state, []}, fn
  {:project_selected, path}, {s, effs} ->
    new_state = %{s |
      screen: :dashboard,
      project_path: path,
      connection_status: :connecting
    }
    OrchestratorTui.RecentProjects.add(path)
    # Start connection
    OrchestratorTui.Connection.connect(path)
    {new_state, effs}
  _, acc -> acc
end)
```

**Step 4: Run tests**

Run: `mix test`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/connection.ex
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat: wire up TUI connection to backend"
```

---

## Phase 7: Final Integration

### Task 7.1: Update OrchestratorTui.start/1 to Accept Options

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui.ex`

**Step 1: Update start function**

```elixir
defmodule OrchestratorTui do
  @moduledoc """
  Terminal UI for the Orchestrator.
  """

  @doc """
  Starts the TUI application.

  ## Options
  - `:project_path` - Path to project (optional, shows selector if not provided)
  """
  @spec start(keyword()) :: :ok | {:error, term()}
  def start(opts \\ []) do
    # Start the Connection GenServer
    {:ok, _} = OrchestratorTui.Connection.start_link(app_pid: self())

    # Start term_ui with options passed to App.init
    TermUI.Runtime.run(root: OrchestratorTui.App, opts: opts)
  end
end
```

**Step 2: Run full test suite**

Run: `mix test`
Expected: All tests pass

**Step 3: Manual test**

Run: `mix run run_tui.exs`
Expected: Project selector appears

Run: `mix run run_tui.exs /tmp/test`
Expected: Dashboard appears with project path

**Step 4: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui.ex
git commit -m "feat: complete TUI integration with project selection and chat"
```

---

## Summary

This plan implements:

1. **CLI argument parsing** - Accept project path on command line
2. **Recent projects storage** - Persist and load from ~/.config/orchestrator/recent.json
3. **Project selector screen** - Navigate recent projects or enter new path
4. **Dashboard enhancements** - Status bar, action keys (c, s, x, r)
5. **Chat mode screen** - Split view with conversation and activity panels
6. **Backend channel integration** - Handle TUI events in ProjectChannel
7. **Connection wiring** - Connect TUI to backend via WebSocket

**Not included (future work):**
- Actual WebSocket connection (needs websocket_client integration)
- Real lead agent spawning and chat
- Streaming output from agents
- Bead refresh from disk
