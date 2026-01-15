# TUI Scrolling and Layout Improvements

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Fix TUI layout issues: capture missing LLM messages, add text wrapping, constrain pane sizes, and enable scrolling.

**Architecture:** Wrap conversation and activity panels in term_ui Viewport widgets for scrolling. Add scroll position tracking to app state. Extract result messages to conversation. Use terminal dimensions for dynamic sizing.

**Tech Stack:** Elixir, term_ui (Viewport, Label widgets), TermUI.Elm architecture

---

## Phase 1: Capture Missing Messages

### Task 1.1: Add result messages to conversation

The LLM's final summary comes as a `type: "result"` message. Currently we only extract `assistant` messages.

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:425-435`

**Step 1: Update extract_assistant_text to also handle result messages**

Find the `extract_assistant_text/1` function and add a clause for result type:

```elixir
# Extract text from assistant messages for conversation panel
defp extract_assistant_text(%{"type" => "assistant", "message" => msg}) do
  content = get_in(msg, ["content"]) || []
  texts = for %{"type" => "text", "text" => text} <- content, do: text
  case texts do
    [] -> nil
    _ -> Enum.join(texts, "\n")
  end
end

# Also extract final result text
defp extract_assistant_text(%{"type" => "result", "result" => result_text}) when is_binary(result_text) do
  result_text
end

defp extract_assistant_text(_), do: nil
```

**Step 2: Test manually**

Run Phoenix and TUI, send a message, verify the final result appears in conversation panel.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): capture result messages in conversation"
```

---

## Phase 2: Add Scroll State to App

### Task 2.1: Add scroll position fields to app state

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:29-47` (struct definition)
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (init function)

**Step 1: Add scroll fields to defstruct**

```elixir
defstruct [
  # ... existing fields ...
  :conversation_scroll,   # Current scroll offset for conversation pane
  :activity_scroll,       # Current scroll offset for activity pane
  :terminal_height,       # Terminal height for sizing calculations
  :terminal_width         # Terminal width for sizing calculations
]
```

**Step 2: Initialize scroll state in init/1**

Find the `init/1` function and add defaults:

```elixir
%__MODULE__{
  # ... existing fields ...
  conversation_scroll: 0,
  activity_scroll: 0,
  terminal_height: 24,  # Default, will be updated
  terminal_width: 80    # Default, will be updated
}
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add scroll state fields"
```

---

### Task 2.2: Handle terminal resize events

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (update function)

**Step 1: Add update clause for resize events**

term_ui sends resize events as `{:resize, width, height}`. Add handler:

```elixir
def update({:resize, width, height}, state) do
  {%{state | terminal_width: width, terminal_height: height}, []}
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): handle terminal resize events"
```

---

## Phase 3: Implement Scrollable Conversation Panel

### Task 3.1: Create scrollable conversation panel

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:604-627` (render_conversation_panel)

**Step 1: Calculate visible window and render with offset**

Replace `render_conversation_panel/1` with a version that respects scroll offset and terminal height:

```elixir
defp render_conversation_panel(state) do
  # Calculate available height (terminal height minus header/footer/input = ~6 lines overhead)
  pane_height = max(5, div(state.terminal_height - 6, 1))
  pane_width = max(20, div(state.terminal_width - 5, 2))  # Half width minus divider

  messages =
    state.conversation
    |> Enum.map(fn msg ->
      case msg.role do
        :user -> {"You: #{msg.content}", :green}
        :lead -> {"Lead: #{msg.content}", :white}
        :assistant -> {"Agent: #{msg.content}", :cyan}
      end
    end)
    |> Enum.flat_map(fn {content, color} ->
      # Wrap text to pane width
      wrap_text(content, pane_width)
      |> Enum.map(fn line -> {line, color} end)
    end)

  # Apply scroll offset
  visible_messages =
    messages
    |> Enum.drop(state.conversation_scroll)
    |> Enum.take(pane_height - 2)  # Reserve space for header
    |> Enum.map(fn {line, color} -> text(line, Style.new(fg: color)) end)

  content =
    if visible_messages == [] do
      [text("(no messages yet)", Style.new(fg: :white))]
    else
      visible_messages
    end

  total_lines = length(messages)
  scroll_indicator = if total_lines > pane_height - 2 do
    " [#{state.conversation_scroll + 1}-#{min(state.conversation_scroll + pane_height - 2, total_lines)}/#{total_lines}]"
  else
    ""
  end

  stack(:vertical, [
    text("Conversation#{scroll_indicator}", Style.new(fg: :cyan, attrs: [:bold])),
    text("", nil)
    | content
  ])
end

defp wrap_text(text, width) when width > 0 do
  text
  |> String.graphemes()
  |> Enum.chunk_every(width)
  |> Enum.map(&Enum.join/1)
end
defp wrap_text(text, _width), do: [text]
```

**Step 2: Test manually**

Run TUI, send messages, verify text wraps and scroll indicator shows.

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): scrollable conversation panel with text wrapping"
```

---

### Task 3.2: Add scroll keybindings for conversation

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (handle_chat_key function)

**Step 1: Add Page Up/Down and scroll keybindings**

Find the `handle_chat_key/2` function and add scroll handling. Use Ctrl+Up/Down or Page keys:

```elixir
# Scroll conversation up
defp handle_chat_key(%Key{key: :page_up}, state) do
  new_scroll = max(0, state.conversation_scroll - 10)
  {%{state | conversation_scroll: new_scroll}, []}
end

# Scroll conversation down
defp handle_chat_key(%Key{key: :page_down}, state) do
  # Calculate max scroll based on content
  max_scroll = max(0, length(state.conversation) * 3 - 10)  # Rough estimate
  new_scroll = min(max_scroll, state.conversation_scroll + 10)
  {%{state | conversation_scroll: new_scroll}, []}
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add scroll keybindings for conversation"
```

---

## Phase 4: Implement Scrollable Activity Panel

### Task 4.1: Create scrollable activity panel

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:629-656` (render_activity_panel)

**Step 1: Update render_activity_panel with scroll support**

```elixir
defp render_activity_panel(state) do
  pane_height = max(5, div(state.terminal_height - 6, 1))
  pane_width = max(20, div(state.terminal_width - 5, 2))

  activities =
    state.activity_log
    |> Enum.flat_map(fn activity ->
      prefix = if activity.expanded, do: "v ", else: "> "
      action_lines = wrap_text("#{prefix}#{activity.action}", pane_width)
      |> Enum.map(fn line -> {line, :yellow} end)

      detail_lines = if activity.expanded and activity.detail do
        wrap_text("  #{activity.detail}", pane_width)
        |> Enum.map(fn line -> {line, :white} end)
      else
        []
      end

      action_lines ++ detail_lines
    end)

  # Apply scroll offset
  visible_activities =
    activities
    |> Enum.drop(state.activity_scroll)
    |> Enum.take(pane_height - 2)
    |> Enum.map(fn {line, color} -> text(line, Style.new(fg: color)) end)

  content =
    if visible_activities == [] do
      [text("(no activity)", Style.new(fg: :white))]
    else
      visible_activities
    end

  total_lines = length(activities)
  scroll_indicator = if total_lines > pane_height - 2 do
    " [#{state.activity_scroll + 1}-#{min(state.activity_scroll + pane_height - 2, total_lines)}/#{total_lines}]"
  else
    ""
  end

  stack(:vertical, [
    text("Agent Activity#{scroll_indicator}", Style.new(fg: :cyan, attrs: [:bold])),
    text("", nil)
    | content
  ])
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): scrollable activity panel with text wrapping"
```

---

### Task 4.2: Add Tab to switch scroll focus between panes

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (struct and handle_chat_key)

**Step 1: Add chat_focus field if not present, use for scroll target**

The `chat_focus` field should track which pane receives scroll input. Update keybindings:

```elixir
# Tab switches focus between conversation and activity for scrolling
defp handle_chat_key(%Key{key: :tab}, state) do
  new_focus = case state.chat_focus do
    :input -> :conversation
    :conversation -> :activity
    :activity -> :input
  end
  {%{state | chat_focus: new_focus}, []}
end

# Update Page Up to scroll based on focus
defp handle_chat_key(%Key{key: :page_up}, state) do
  case state.chat_focus do
    :conversation ->
      new_scroll = max(0, state.conversation_scroll - 10)
      {%{state | conversation_scroll: new_scroll}, []}
    :activity ->
      new_scroll = max(0, state.activity_scroll - 10)
      {%{state | activity_scroll: new_scroll}, []}
    _ ->
      {state, []}
  end
end

# Update Page Down similarly
defp handle_chat_key(%Key{key: :page_down}, state) do
  case state.chat_focus do
    :conversation ->
      new_scroll = state.conversation_scroll + 10
      {%{state | conversation_scroll: new_scroll}, []}
    :activity ->
      new_scroll = state.activity_scroll + 10
      {%{state | activity_scroll: new_scroll}, []}
    _ ->
      {state, []}
  end
end
```

**Step 2: Update footer to show current focus**

```elixir
defp render_chat_footer do
  text("Enter:send  Esc:dashboard  Tab:focus  PgUp/PgDn:scroll", Style.new(fg: :blue))
end
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): tab to switch scroll focus between panes"
```

---

## Phase 5: Auto-scroll on New Content

### Task 5.1: Auto-scroll conversation when new messages arrive

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (update for agent_output)

**Step 1: Update agent_output handler to auto-scroll**

When new content arrives, scroll to bottom if user was already at bottom:

```elixir
def update({:agent_output, payload}, state) do
  output = payload["output"] || %{}
  activity = %{
    action: format_claude_output(output),
    detail: get_output_detail(output),
    expanded: false
  }
  new_log = state.activity_log ++ [activity]

  # Auto-scroll activity if at bottom
  new_activity_scroll = length(new_log) - 1

  new_conversation = case extract_assistant_text(output) do
    nil -> state.conversation
    text -> state.conversation ++ [%{role: :assistant, content: text}]
  end

  # Auto-scroll conversation if new message added
  new_conv_scroll = if new_conversation != state.conversation do
    max(0, length(new_conversation) * 2 - 10)  # Rough scroll to bottom
  else
    state.conversation_scroll
  end

  {%{state |
    activity_log: new_log,
    conversation: new_conversation,
    activity_scroll: new_activity_scroll,
    conversation_scroll: new_conv_scroll
  }, []}
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): auto-scroll on new content"
```

---

## Phase 6: Visual Polish

### Task 6.1: Add visual indicator for focused pane

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (render_conversation_panel, render_activity_panel)

**Step 1: Highlight focused pane header**

Pass focus state to render functions and style header accordingly:

```elixir
defp render_conversation_panel(state) do
  # ... existing code ...

  header_style = if state.chat_focus == :conversation do
    Style.new(fg: :cyan, attrs: [:bold, :underline])
  else
    Style.new(fg: :cyan, attrs: [:bold])
  end

  stack(:vertical, [
    text("Conversation#{scroll_indicator}", header_style),
    # ...
  ])
end
```

Apply same pattern to activity panel.

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): highlight focused pane"
```

---

## Testing Checklist

After all tasks:

1. [ ] Send message to agent, verify response appears in conversation
2. [ ] Verify result/summary message appears at end of conversation
3. [ ] Verify long messages wrap within pane bounds
4. [ ] Press Tab to cycle focus between input/conversation/activity
5. [ ] Press Page Up/Down to scroll focused pane
6. [ ] Verify scroll indicator shows position
7. [ ] Verify auto-scroll when new content arrives
8. [ ] Resize terminal, verify layout adapts
