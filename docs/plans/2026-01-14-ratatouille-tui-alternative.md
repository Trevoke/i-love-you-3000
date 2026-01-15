# Ratatouille TUI Alternative Implementation

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Create an alternative TUI implementation using [Ratatouille](https://github.com/ndreynolds/ratatouille) to compare stability and features against term_ui.

**Architecture:** Elm Architecture (init/update/render) with shared Connection/WebSocket modules. Ratatouille handles terminal rendering via ex_termbox, which has mature resize handling built-in.

**Tech Stack:** Elixir, Ratatouille ~> 0.5.0, ex_termbox (bundled), shared WebSocket connection code

---

## Phase 1: Project Setup

### Task 1.1: Add Ratatouille dependency

**Files:**
- Modify: `apps/orchestrator_tui/mix.exs`

**Step 1: Add ratatouille to deps**

Add to the deps function:

```elixir
{:ratatouille, "~> 0.5.0"}
```

**Step 2: Fetch dependencies**

```bash
mix deps.get
```

**Step 3: Verify installation**

```bash
mix deps.compile ratatouille
```

**Step 4: Commit**

```bash
git add apps/orchestrator_tui/mix.exs mix.lock
git commit -m "deps: add ratatouille for alternative TUI"
```

---

### Task 1.2: Create module structure

**Files:**
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`
- Create: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille.ex`

**Step 1: Create the entry point module**

```elixir
# apps/orchestrator_tui/lib/orchestrator_tui/ratatouille.ex
defmodule OrchestratorTui.Ratatouille do
  @moduledoc """
  Alternative TUI implementation using Ratatouille.

  Usage:
    OrchestratorTui.Ratatouille.start()
    OrchestratorTui.Ratatouille.start(project_path: "/path/to/project")
  """

  def start(opts \\ []) do
    app_opts = [app: OrchestratorTui.Ratatouille.App]

    # Pass project_path through to init context
    app_opts = if path = Keyword.get(opts, :project_path) do
      Keyword.put(app_opts, :context, %{project_path: path})
    else
      app_opts
    end

    Ratatouille.run(app_opts)
  end
end
```

**Step 2: Create skeleton app module**

```elixir
# apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
defmodule OrchestratorTui.Ratatouille.App do
  @moduledoc """
  Main Ratatouille app implementing the Elm Architecture.
  """

  @behaviour Ratatouille.App

  import Ratatouille.View
  import Ratatouille.Constants, only: [key: 1]

  alias OrchestratorTui.Connection

  defstruct [
    :screen,
    :project_path,
    :connection_status,
    :agents,
    :beads,
    :conversation,
    :activity_log,
    :chat_input,
    :chat_focus,
    :selected_agent,
    :selected_bead,
    :selector_state
  ]

  # Elm Architecture callbacks

  @impl true
  def init(context) do
    project_path = get_in(context, [:context, :project_path])

    %__MODULE__{
      screen: if(project_path, do: :dashboard, else: :project_selector),
      project_path: project_path,
      connection_status: :disconnected,
      agents: [],
      beads: [],
      conversation: [],
      activity_log: [],
      chat_input: "",
      chat_focus: :input,
      selected_agent: 0,
      selected_bead: 0,
      selector_state: %{
        recent: OrchestratorTui.RecentProjects.list(),
        selected: 0,
        input_mode: false,
        input_buffer: ""
      }
    }
  end

  @impl true
  def update(model, msg) do
    model  # Placeholder - will implement in later tasks
  end

  @impl true
  def render(model) do
    view do
      label(content: "Ratatouille TUI - Coming Soon")
    end
  end
end
```

**Step 3: Create run script**

```elixir
# run_ratatouille_tui.exs
path = case System.argv() do
  [path | _] -> path
  [] -> nil
end

OrchestratorTui.Ratatouille.start(project_path: path)
```

**Step 4: Test skeleton runs**

```bash
mix run run_ratatouille_tui.exs
```

Press `q` to quit. Should show "Ratatouille TUI - Coming Soon".

**Step 5: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille.ex \
        apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex \
        run_ratatouille_tui.exs
git commit -m "feat(tui): add ratatouille app skeleton"
```

---

## Phase 2: Project Selector Screen

### Task 2.1: Implement project selector view

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Add render_project_selector function**

```elixir
defp render_project_selector(model) do
  recent = model.selector_state.recent
  selected = model.selector_state.selected
  input_mode = model.selector_state.input_mode
  input_buffer = model.selector_state.input_buffer

  view do
    panel(title: "I Love You 3000 - Select Project", height: :fill) do
      if input_mode do
        label(content: "Enter project path:")
        label(content: "> #{input_buffer}_", attributes: [:bold])
      else
        label(content: "Recent Projects:", attributes: [:bold])
        label(content: "")

        for {path, idx} <- Enum.with_index(recent) do
          if idx == selected do
            label(content: "> #{path}", color: :cyan, attributes: [:bold])
          else
            label(content: "  #{path}")
          end
        end

        label(content: "")
        label(content: "[n] New path  [Enter] Select  [q] Quit", color: :white)
      end
    end
  end
end
```

**Step 2: Update render/1 to dispatch**

```elixir
@impl true
def render(model) do
  case model.screen do
    :project_selector -> render_project_selector(model)
    :dashboard -> render_dashboard(model)
    :chat -> render_chat(model)
  end
end

defp render_dashboard(model) do
  view do
    label(content: "Dashboard - TODO")
  end
end

defp render_chat(model) do
  view do
    label(content: "Chat - TODO")
  end
end
```

**Step 3: Test**

```bash
mix run run_ratatouille_tui.exs
```

Should show project selector with recent projects list.

**Step 4: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): project selector view"
```

---

### Task 2.2: Implement project selector navigation

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Add update handlers for project selector**

```elixir
@impl true
def update(model, msg) do
  case {model.screen, msg} do
    # Quit
    {_, {:event, %{ch: ?q}}} ->
      model

    # Project selector navigation
    {:project_selector, {:event, %{key: key(:arrow_down)}}} ->
      update_selector(model, :down)

    {:project_selector, {:event, %{ch: ?j}}} ->
      update_selector(model, :down)

    {:project_selector, {:event, %{key: key(:arrow_up)}}} ->
      update_selector(model, :up)

    {:project_selector, {:event, %{ch: ?k}}} ->
      update_selector(model, :up)

    {:project_selector, {:event, %{ch: ?n}}} when not model.selector_state.input_mode ->
      put_in(model.selector_state.input_mode, true)

    {:project_selector, {:event, %{key: key(:enter)}}} ->
      handle_selector_enter(model)

    {:project_selector, {:event, %{key: key(:escape)}}} ->
      put_in(model.selector_state.input_mode, false)
      |> put_in([:selector_state, :input_buffer], "")

    {:project_selector, {:event, %{ch: ch}}} when model.selector_state.input_mode and ch != 0 ->
      update_in(model.selector_state.input_buffer, &(&1 <> <<ch::utf8>>))

    {:project_selector, {:event, %{key: key(:backspace)}}} when model.selector_state.input_mode ->
      update_in(model.selector_state.input_buffer, &String.slice(&1, 0..-2//1))

    # Default: ignore unknown events
    _ ->
      model
  end
end

defp update_selector(model, direction) do
  max_idx = length(model.selector_state.recent) - 1
  current = model.selector_state.selected

  new_idx = case direction do
    :down -> min(current + 1, max_idx)
    :up -> max(current - 1, 0)
  end

  put_in(model.selector_state.selected, new_idx)
end

defp handle_selector_enter(model) do
  if model.selector_state.input_mode do
    path = model.selector_state.input_buffer
    if path != "" and File.dir?(path) do
      select_project(model, path)
    else
      model
    end
  else
    path = Enum.at(model.selector_state.recent, model.selector_state.selected)
    if path, do: select_project(model, path), else: model
  end
end

defp select_project(model, path) do
  OrchestratorTui.RecentProjects.add(path)
  Connection.connect(path)

  %{model |
    screen: :dashboard,
    project_path: path,
    connection_status: :connecting
  }
end
```

**Step 2: Test navigation**

Run the TUI and verify:
- j/k and arrow keys navigate the list
- n enters new path mode
- Enter selects a project
- Escape cancels input mode

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): project selector navigation"
```

---

## Phase 3: Dashboard Screen

### Task 3.1: Implement dashboard layout

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Create dashboard view with three panels**

```elixir
defp render_dashboard(model) do
  view do
    row do
      # Left panel: Agents
      column(size: 4) do
        panel(title: "Agents", height: :fill) do
          if model.agents == [] do
            label(content: "(no agents)")
          else
            for {agent, idx} <- Enum.with_index(model.agents) do
              selected = idx == model.selected_agent
              status_color = agent_status_color(agent)

              if selected do
                label(content: "> #{agent.id}", color: status_color, attributes: [:bold])
              else
                label(content: "  #{agent.id}", color: status_color)
              end
            end
          end
        end
      end

      # Middle panel: Beads
      column(size: 4) do
        panel(title: "Beads", height: :fill) do
          if model.beads == [] do
            label(content: "(no beads)")
          else
            for {bead, idx} <- Enum.with_index(model.beads) do
              selected = idx == model.selected_bead
              status = bead_status_icon(bead)

              if selected do
                label(content: "> #{status} #{bead.title}", attributes: [:bold])
              else
                label(content: "  #{status} #{bead.title}")
              end
            end
          end
        end
      end

      # Right panel: Detail
      column(size: 4) do
        panel(title: "Detail", height: :fill) do
          render_detail(model)
        end
      end
    end

    # Footer
    label(content: "[c] Chat  [s] Start swarm  [q] Quit", color: :cyan)
  end
end

defp agent_status_color(agent) do
  case agent.status do
    :running -> :green
    :stopped -> :red
    :idle -> :yellow
    _ -> :white
  end
end

defp bead_status_icon(bead) do
  case bead.status do
    :ready -> "○"
    :in_progress -> "◐"
    :complete -> "●"
    :blocked -> "✗"
    _ -> "?"
  end
end

defp render_detail(model) do
  cond do
    agent = Enum.at(model.agents, model.selected_agent) ->
      [
        label(content: "Agent: #{agent.id}", attributes: [:bold]),
        label(content: "Status: #{agent.status}"),
        label(content: "Type: #{agent.type}")
      ]

    bead = Enum.at(model.beads, model.selected_bead) ->
      [
        label(content: "Bead: #{bead.title}", attributes: [:bold]),
        label(content: "Status: #{bead.status}"),
        label(content: bead.description || "(no description)")
      ]

    true ->
      label(content: "(select an item)")
  end
end
```

**Step 2: Test layout**

```bash
mix run run_ratatouille_tui.exs /path/to/project
```

Verify the three-panel layout renders correctly.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): dashboard layout"
```

---

### Task 3.2: Dashboard navigation and actions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Add dashboard event handlers**

Add these clauses to the update/2 function:

```elixir
# Dashboard navigation
{:dashboard, {:event, %{key: key(:arrow_down)}}} ->
  update_in(model.selected_agent, &min(&1 + 1, length(model.agents) - 1))

{:dashboard, {:event, %{key: key(:arrow_up)}}} ->
  update_in(model.selected_agent, &max(&1 - 1, 0))

{:dashboard, {:event, %{ch: ?j}}} ->
  update_in(model.selected_agent, &min(&1 + 1, length(model.agents) - 1))

{:dashboard, {:event, %{ch: ?k}}} ->
  update_in(model.selected_agent, &max(&1 - 1, 0))

{:dashboard, {:event, %{ch: ?c}}} ->
  %{model | screen: :chat}

{:dashboard, {:event, %{ch: ?s}}} ->
  Connection.start_swarm()
  model
```

**Step 2: Test navigation**

Run and verify j/k navigate agents, c switches to chat, s starts swarm.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): dashboard navigation"
```

---

## Phase 4: Chat Screen

### Task 4.1: Implement chat layout

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Create chat view with conversation and activity panels**

```elixir
defp render_chat(model) do
  project_name = Path.basename(model.project_path || "")

  view do
    # Header
    row do
      column(size: 12) do
        label(content: "Chat - #{project_name}", attributes: [:bold], color: :cyan)
      end
    end

    # Main content: two panels
    row do
      # Conversation panel
      column(size: 6) do
        panel(title: panel_title("Conversation", model.chat_focus == :conversation), height: :fill) do
          if model.conversation == [] do
            label(content: "(no messages yet)")
          else
            for msg <- model.conversation do
              {prefix, color} = case msg.role do
                :user -> {"You: ", :green}
                :assistant -> {"Agent: ", :cyan}
                :lead -> {"Lead: ", :white}
              end
              label(content: prefix <> msg.content, color: color)
            end
          end
        end
      end

      # Activity panel
      column(size: 6) do
        panel(title: panel_title("Activity", model.chat_focus == :activity), height: :fill) do
          if model.activity_log == [] do
            label(content: "(no activity)")
          else
            for activity <- model.activity_log do
              label(content: "> #{activity.action}", color: :yellow)
              if activity.detail do
                label(content: "  #{activity.detail}", color: :white)
              end
            end
          end
        end
      end
    end

    # Input area
    row do
      column(size: 12) do
        label(content: "> #{model.chat_input}_", color: :green)
      end
    end

    # Footer
    label(content: "Enter:send  Esc:dashboard  Tab:focus", color: :cyan)
  end
end

defp panel_title(title, focused) do
  if focused, do: "* #{title} *", else: title
end
```

**Step 2: Test chat layout**

Run, select project, press 'c' to enter chat mode.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): chat layout"
```

---

### Task 4.2: Chat input and message handling

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Add chat event handlers**

```elixir
# Chat input
{:chat, {:event, %{ch: ch}}} when ch != 0 ->
  update_in(model.chat_input, &(&1 <> <<ch::utf8>>))

{:chat, {:event, %{key: key(:backspace)}}} ->
  update_in(model.chat_input, &String.slice(&1, 0..-2//1))

{:chat, {:event, %{key: key(:enter)}}} when model.chat_input != "" ->
  Connection.send_chat(model.chat_input)
  new_msg = %{role: :user, content: model.chat_input}
  model
  |> update_in([:conversation], &(&1 ++ [new_msg]))
  |> put_in([:chat_input], "")

{:chat, {:event, %{key: key(:escape)}}} ->
  %{model | screen: :dashboard}

{:chat, {:event, %{key: key(:tab)}}} ->
  new_focus = case model.chat_focus do
    :input -> :conversation
    :conversation -> :activity
    :activity -> :input
  end
  %{model | chat_focus: new_focus}
```

**Step 2: Test chat input**

Run, go to chat, type message, press Enter.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): chat input handling"
```

---

## Phase 5: WebSocket Integration

### Task 5.1: Handle incoming messages from Connection

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Add subscription/message handling**

Ratatouille supports subscriptions for external messages. Add:

```elixir
@impl true
def subscribe(_model) do
  # Subscribe to messages from the Connection GenServer
  # Ratatouille will forward these to update/2
  :ok
end
```

**Step 2: Add update handlers for connection messages**

```elixir
# Connection status
{_, {:connection_status, status}} ->
  %{model | connection_status: status}

# Agent updates
{_, {:agent_spawned, agent}} ->
  update_in(model.agents, &(&1 ++ [agent]))

{_, {:agent_stopped, agent_id}} ->
  update_in(model.agents, &Enum.reject(&1, fn a -> a.id == agent_id end))

# Sandbox output (activity + conversation)
{_, {:sandbox_output, _container_id, output}} ->
  activity = %{
    action: format_output_type(output),
    detail: get_output_detail(output)
  }

  new_conversation = case extract_assistant_text(output) do
    nil -> model.conversation
    text -> model.conversation ++ [%{role: :assistant, content: text}]
  end

  %{model |
    activity_log: model.activity_log ++ [activity],
    conversation: new_conversation
  }

# Chat response
{_, {:chat_response, content}} ->
  msg = %{role: :assistant, content: content}
  update_in(model.conversation, &(&1 ++ [msg]))
```

**Step 3: Add helper functions**

```elixir
defp format_output_type(output) do
  case output["type"] do
    "assistant" -> "Assistant message"
    "result" -> "Result"
    "tool_use" -> "Tool: #{get_in(output, ["tool_use", "name"]) || "unknown"}"
    "system" -> "System"
    type -> type || "unknown"
  end
end

defp get_output_detail(output) do
  case output["type"] do
    "tool_use" -> get_in(output, ["tool_use", "input"]) |> inspect(limit: 50)
    _ -> nil
  end
end

defp extract_assistant_text(%{"type" => "assistant", "message" => msg}) do
  content = get_in(msg, ["content"]) || []
  texts = for %{"type" => "text", "text" => text} <- content, do: text
  case texts do
    [] -> nil
    _ -> Enum.join(texts, "\n")
  end
end

defp extract_assistant_text(%{"type" => "result", "result" => text}) when is_binary(text) do
  text
end

defp extract_assistant_text(_), do: nil
```

**Step 4: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): websocket message handling"
```

---

### Task 5.2: Connect Ratatouille to Connection GenServer

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex`

**Step 1: Add support for Ratatouille runtime**

The Connection module needs to send messages to the Ratatouille runtime. Ratatouille uses a different mechanism than term_ui. Check if we need to adjust how messages are dispatched.

For now, Connection can use `send/2` to the registered runtime process. Ratatouille's runtime handles incoming messages via its event loop.

**Step 2: Test end-to-end**

1. Start Phoenix server
2. Run Ratatouille TUI
3. Select project
4. Verify connection status updates
5. Start swarm, verify agents appear

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/connection.ex
git commit -m "feat(tui): connection support for ratatouille"
```

---

## Phase 6: Polish and Testing

### Task 6.1: Add scrolling to panels

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex`

**Step 1: Use viewport for scrollable content**

Replace panel contents with viewport wrappers:

```elixir
panel(title: "Conversation", height: :fill) do
  viewport(offset_y: model.conversation_scroll) do
    # ... content ...
  end
end
```

**Step 2: Add scroll state and handlers**

Add to struct:
```elixir
:conversation_scroll,
:activity_scroll
```

Add scroll handlers for Page Up/Down.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/ratatouille/app.ex
git commit -m "feat(tui/ratatouille): scrollable panels"
```

---

### Task 6.2: Test resize handling

**Step 1: Run TUI and resize terminal**

Ratatouille should handle resize automatically via ex_termbox.

**Step 2: Verify layout adapts**

Check that panels resize proportionally.

**Step 3: Document any issues**

If resize has problems, note them for comparison with term_ui.

---

## Testing Checklist

After all tasks:

1. [ ] `mix run run_ratatouille_tui.exs` starts without errors
2. [ ] Project selector shows recent projects
3. [ ] j/k navigation works in all screens
4. [ ] Enter selects project and connects
5. [ ] Dashboard shows three panels
6. [ ] 'c' switches to chat mode
7. [ ] Chat input works, messages sent
8. [ ] Activity log updates with agent output
9. [ ] Terminal resize works correctly
10. [ ] 'q' quits cleanly from any screen

---

## Comparison Notes

After implementation, compare:

| Feature | term_ui | Ratatouille |
|---------|---------|-------------|
| Resize handling | Manual SIGWINCH workaround needed | Built-in via ex_termbox |
| Rendering stability | Black screen bug on resize | TBD |
| Widget variety | Rich (SplitPane, etc.) | Basic (panel, label, table) |
| Elm Architecture | Custom implementation | Well-documented pattern |
| Maturity | Newer, some bugs | Stable, widely used |

Sources:
- [Ratatouille GitHub](https://github.com/ndreynolds/ratatouille)
- [Ratatouille HexDocs](https://hexdocs.pm/ratatouille/readme.html)
- [Hex Package](https://hex.pm/packages/ratatouille)
