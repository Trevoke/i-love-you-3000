# TUI Size-Sensitive Views Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make all TUI views (dashboard, project selector) dynamically size based on terminal dimensions, with scrolling and padding like the chat view.

**Architecture:** Add dimension calculation functions for each screen. Pass calculated widths/heights to panel renderers. Add scroll state fields and scroll handling. Pad content to fill available space for stable layouts.

**Tech Stack:** Elixir, term_ui, TermUI.Elm architecture

---

## Phase 1: Dashboard Layout Constants and Dimension Calculation

### Task 1.1: Add dashboard layout constants

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:27-36`

**Step 1: Add layout constants for dashboard**

Find the existing layout constants section and add dashboard constants:

```elixir
# Layout constants for dashboard screen
@dashboard_header_lines 2      # Header + divider
@dashboard_footer_lines 3      # Blank + divider + footer
@dashboard_left_width_pct 40   # Left column percentage (agents + beads)
@dashboard_right_width_pct 60  # Right column percentage (detail)
@dashboard_divider_width 2     # "  " between columns
@panel_border_overhead 2       # Top + bottom border lines
@panel_min_width 20            # Minimum panel width
@panel_min_height 5            # Minimum panel height
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add dashboard layout constants"
```

---

### Task 1.2: Add scroll state fields for dashboard panels

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (struct definition around line 40-60)
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (init_dashboard function)

**Step 1: Add scroll fields to defstruct**

Find the defstruct and add:

```elixir
:agents_scroll,        # Scroll offset for agents panel
:beads_scroll,         # Scroll offset for beads panel
:detail_scroll         # Scroll offset for detail panel
```

**Step 2: Initialize scroll state in init_dashboard**

Find `init_dashboard/1` and add to the struct initialization:

```elixir
agents_scroll: 0,
beads_scroll: 0,
detail_scroll: 0
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add dashboard scroll state fields"
```

---

### Task 1.3: Create dashboard dimension calculation function

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (add near chat_pane_dimensions)

**Step 1: Add dashboard_pane_dimensions function**

Add after `chat_pane_dimensions/1`:

```elixir
# Calculate dashboard pane dimensions based on terminal size
# Returns {left_width, right_width, panel_height}
defp dashboard_pane_dimensions(state) do
  # Available height for panels (minus header/footer overhead)
  total_overhead = @dashboard_header_lines + @dashboard_footer_lines
  available_height = max(@panel_min_height, state.terminal_height - total_overhead)

  # Split width between left column (agents+beads) and right column (detail)
  available_width = state.terminal_width - @dashboard_divider_width
  left_width = max(@panel_min_width, div(available_width * @dashboard_left_width_pct, 100))
  right_width = max(@panel_min_width, available_width - left_width)

  {left_width, right_width, available_height}
end

# Calculate height for agents and beads panels (split left column)
# Returns {agents_height, beads_height} - visible content lines (excluding borders/headers)
defp dashboard_left_panel_heights(total_height) do
  # Split left column: agents gets 40%, beads gets 60%
  # Account for panel title (1 line) and border (2 lines) per panel, plus 1 line gap
  panels_overhead = 2 * (@panel_border_overhead + 1) + 1  # 2 panels + gap
  content_height = max(4, total_height - panels_overhead)

  agents_visible = max(2, div(content_height * 40, 100))
  beads_visible = max(2, content_height - agents_visible)

  {agents_visible, beads_visible}
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add dashboard dimension calculation"
```

---

## Phase 2: Update Dashboard Panel Renderers

### Task 2.1: Update render_bordered_list to accept dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:1002-1020` (render_bordered_list)

**Step 1: Update function signature and implementation**

Replace `render_bordered_list/3` with:

```elixir
defp render_bordered_list(items, style, is_active, width, visible_lines, scroll_offset) do
  border_char = if is_active, do: "=", else: "-"
  inner_width = width - 2  # Account for | borders

  # Clamp scroll to valid range
  max_scroll = max(0, length(items) - visible_lines)
  effective_scroll = min(scroll_offset, max_scroll)

  # Get visible items
  visible_items = items
    |> Enum.drop(effective_scroll)
    |> Enum.take(visible_lines)

  # Pad to fill visible_lines
  padding_needed = max(0, visible_lines - length(visible_items))
  padded_items = visible_items ++ List.duplicate("", padding_needed)

  top = "+" <> String.duplicate(border_char, inner_width) <> "+"
  bottom = "+" <> String.duplicate(border_char, inner_width) <> "+"

  # Add scroll indicator to bottom border if scrollable
  bottom = if length(items) > visible_lines do
    indicator = " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, length(items))}/#{length(items)}] "
    indicator_start = div(inner_width - String.length(indicator), 2)
    if indicator_start > 0 do
      prefix = String.duplicate(border_char, indicator_start)
      suffix_len = inner_width - indicator_start - String.length(indicator)
      suffix = String.duplicate(border_char, max(0, suffix_len))
      "+" <> prefix <> indicator <> suffix <> "+"
    else
      bottom
    end
  else
    bottom
  end

  item_lines =
    padded_items
    |> Enum.map(fn item ->
      truncated = String.slice(item, 0, inner_width)
      padded = String.pad_trailing(truncated, inner_width)
      text("|" <> padded <> "|", style)
    end)

  stack(:vertical, [
    text(top, style)
    | item_lines ++ [text(bottom, style)]
  ])
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): update render_bordered_list with dimensions and scrolling"
```

---

### Task 2.2: Update render_bordered_content to accept dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:1022-1041` (render_bordered_content)

**Step 1: Update function signature and implementation**

Replace `render_bordered_content/2` with:

```elixir
defp render_bordered_content(content, style, width, visible_lines, scroll_offset) do
  inner_width = width - 2  # Account for | borders

  # Split content and wrap lines
  lines = content
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      if String.length(line) > inner_width do
        wrap_text(line, inner_width)
      else
        [line]
      end
    end)

  # Clamp scroll to valid range
  max_scroll = max(0, length(lines) - visible_lines)
  effective_scroll = min(scroll_offset, max_scroll)

  # Get visible lines
  visible_content = lines
    |> Enum.drop(effective_scroll)
    |> Enum.take(visible_lines)

  # Pad to fill visible_lines
  padding_needed = max(0, visible_lines - length(visible_content))
  padded_content = visible_content ++ List.duplicate("", padding_needed)

  top = "+" <> String.duplicate("-", inner_width) <> "+"
  bottom = "+" <> String.duplicate("-", inner_width) <> "+"

  # Add scroll indicator if scrollable
  bottom = if length(lines) > visible_lines do
    indicator = " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, length(lines))}/#{length(lines)}] "
    indicator_start = div(inner_width - String.length(indicator), 2)
    if indicator_start > 0 do
      prefix = String.duplicate("-", indicator_start)
      suffix_len = inner_width - indicator_start - String.length(indicator)
      suffix = String.duplicate("-", max(0, suffix_len))
      "+" <> prefix <> indicator <> suffix <> "+"
    else
      bottom
    end
  else
    bottom
  end

  content_lines =
    padded_content
    |> Enum.map(fn line ->
      truncated = String.slice(line, 0, inner_width)
      padded = String.pad_trailing(truncated, inner_width)
      text("|" <> padded <> "|", style)
    end)

  stack(:vertical, [
    text(top, style)
    | content_lines ++ [text(bottom, style)]
  ])
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): update render_bordered_content with dimensions and scrolling"
```

---

### Task 2.3: Update render_agents_panel to use dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:963-974` (render_agents_panel)

**Step 1: Update function to accept and use dimensions**

Replace `render_agents_panel/1` with:

```elixir
defp render_agents_panel(state, width, visible_lines) do
  is_active = state.active_panel == :agents
  border_style = if is_active, do: Style.new(fg: :green), else: Style.new(fg: :white)
  title_style = if is_active, do: Style.new(fg: :green, attrs: [:bold]), else: Style.new(fg: :white)

  items = format_agent_items(state, width - 2)  # Pass inner width for truncation

  stack(:vertical, [
    text("[Agents]", title_style),
    render_bordered_list(items, border_style, is_active, width, visible_lines, state.agents_scroll)
  ])
end
```

**Step 2: Update format_agent_items to accept width**

```elixir
defp format_agent_items(state, max_width) do
  if state.agents == [] do
    ["  (no agents)"]
  else
    state.agents
    |> Enum.with_index()
    |> Enum.map(fn {agent, idx} ->
      prefix = if idx == state.selected_agent, do: "> ", else: "  "
      name = agent[:name] || "Agent #{idx}"
      item = "#{prefix}#{name}"
      String.slice(item, 0, max_width)
    end)
  end
end
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): update render_agents_panel with dimensions"
```

---

### Task 2.4: Update render_beads_panel to use dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:976-987` (render_beads_panel)

**Step 1: Update function to accept and use dimensions**

Replace `render_beads_panel/1` with:

```elixir
defp render_beads_panel(state, width, visible_lines) do
  is_active = state.active_panel == :beads
  border_style = if is_active, do: Style.new(fg: :yellow), else: Style.new(fg: :white)
  title_style = if is_active, do: Style.new(fg: :yellow, attrs: [:bold]), else: Style.new(fg: :white)

  items = format_bead_items(state, width - 2)  # Pass inner width for truncation

  stack(:vertical, [
    text("[Beads]", title_style),
    render_bordered_list(items, border_style, is_active, width, visible_lines, state.beads_scroll)
  ])
end
```

**Step 2: Update format_bead_items to accept width**

```elixir
defp format_bead_items(state, max_width) do
  if state.beads == [] do
    ["  (no beads)"]
  else
    state.beads
    |> Enum.with_index()
    |> Enum.map(fn {bead, idx} ->
      prefix = if idx == state.selected_bead, do: "> ", else: "  "
      status = bead[:status] || "pending"
      name = bead[:name] || "Bead #{idx}"
      item = "#{prefix}#{name} [#{status}]"
      String.slice(item, 0, max_width)
    end)
  end
end
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): update render_beads_panel with dimensions"
```

---

### Task 2.5: Update render_detail_panel to use dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:989-1000` (render_detail_panel)

**Step 1: Update function to accept and use dimensions**

Replace `render_detail_panel/1` with:

```elixir
defp render_detail_panel(state, width, visible_lines) do
  is_active = state.active_panel == :detail
  border_style = if is_active, do: Style.new(fg: :magenta), else: Style.new(fg: :white)
  title_style = if is_active, do: Style.new(fg: :magenta, attrs: [:bold]), else: Style.new(fg: :white)

  content = build_detail_content(state)

  stack(:vertical, [
    text("[Detail]", title_style),
    render_bordered_content(content, border_style, width, visible_lines, state.detail_scroll)
  ])
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): update render_detail_panel with dimensions"
```

---

### Task 2.6: Update render_dashboard to use calculated dimensions

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex:616-642` (render_dashboard)

**Step 1: Update render_dashboard to calculate and pass dimensions**

Replace `render_dashboard/1` with:

```elixir
defp render_dashboard(state) do
  divider_width = max(20, state.terminal_width)

  # Calculate panel dimensions
  {left_width, right_width, panel_height} = dashboard_pane_dimensions(state)
  {agents_visible, beads_visible} = dashboard_left_panel_heights(panel_height)

  # Detail panel gets full height minus title line and borders
  detail_visible = max(2, panel_height - @panel_border_overhead - 1)

  stack(:vertical, [
    # Header with status bar
    render_header(state),
    text(String.duplicate("-", divider_width), Style.new(fg: :blue)),

    # Main content area - side by side panels
    stack(:horizontal, [
      # Left column (Agents + Beads stacked vertically)
      stack(:vertical, [
        render_agents_panel(state, left_width, agents_visible),
        text("", nil),
        render_beads_panel(state, left_width, beads_visible)
      ]),
      text("  ", nil),
      # Right column (Detail panel)
      render_detail_panel(state, right_width, detail_visible)
    ]),

    # Footer with key hints
    text("", nil),
    text(String.duplicate("-", divider_width), Style.new(fg: :blue)),
    render_dashboard_footer(state)
  ])
end
```

**Step 2: Compile and test manually**

```bash
mix compile
```

Run the TUI and verify:
- Panels resize with terminal
- Content is properly constrained
- Scroll indicators show when content overflows

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): integrate calculated dimensions in render_dashboard"
```

---

## Phase 3: Dashboard Scroll Handling

### Task 3.1: Add dashboard scroll keybindings

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` (update function, dashboard key handling)

**Step 1: Find the dashboard key handling section and add scroll support**

Add these update clauses for dashboard scrolling (near the existing dashboard navigation handling):

```elixir
# Dashboard scroll - Page Up
def update(%Event{type: :key, data: %Key{key: :page_up}}, %{screen: :dashboard} = state) do
  new_state = case state.active_panel do
    :agents -> %{state | agents_scroll: max(0, state.agents_scroll - 5)}
    :beads -> %{state | beads_scroll: max(0, state.beads_scroll - 5)}
    :detail -> %{state | detail_scroll: max(0, state.detail_scroll - 5)}
  end
  {new_state, []}
end

# Dashboard scroll - Page Down
def update(%Event{type: :key, data: %Key{key: :page_down}}, %{screen: :dashboard} = state) do
  new_state = case state.active_panel do
    :agents -> %{state | agents_scroll: state.agents_scroll + 5}
    :beads -> %{state | beads_scroll: state.beads_scroll + 5}
    :detail -> %{state | detail_scroll: state.detail_scroll + 5}
  end
  {new_state, []}
end
```

**Step 2: Update dashboard footer to show scroll hint**

Find `render_dashboard_footer/1` and update:

```elixir
defp render_dashboard_footer(_state) do
  text("c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  PgUp/PgDn:scroll  q:quit", Style.new(fg: :cyan))
end
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/app.ex
git commit -m "feat(tui): add dashboard scroll keybindings"
```

---

## Phase 4: Project Selector Size Sensitivity

### Task 4.1: Add scroll state to project selector

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex:10-25`

**Step 1: Add scroll field to defstruct**

Update the defstruct:

```elixir
defstruct [:recent, :selected, :input_mode, :input_buffer, :error, :completions, :completion_index, :completion_base, :scroll_offset]
```

**Step 2: Initialize scroll_offset in init**

```elixir
def init(opts) do
  %__MODULE__{
    recent: Keyword.get(opts, :recent, []),
    selected: 0,
    input_mode: false,
    input_buffer: "",
    error: nil,
    completions: [],
    completion_index: nil,
    completion_base: nil,
    scroll_offset: 0
  }
end
```

**Step 3: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex
git commit -m "feat(tui): add scroll state to project selector"
```

---

### Task 4.2: Add dimension calculation to project selector

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex`

**Step 1: Add layout constants and dimension function**

Add after the defstruct:

```elixir
# Layout constants
@header_lines 3       # Title + divider + blank
@footer_lines 3       # Blank + divider + footer
@list_overhead 4      # "Select a project:" + blank + "New path" + blank
@min_visible_items 3

# Get terminal dimensions
defp terminal_dimensions do
  cols = case :io.columns() do
    {:ok, c} -> max(40, c)
    _ -> 80
  end
  rows = case :io.rows() do
    {:ok, r} -> max(10, r)
    _ -> 24
  end
  {cols, rows}
end

# Calculate visible items for project list
defp visible_items_count do
  {_cols, rows} = terminal_dimensions()
  available = rows - @header_lines - @footer_lines - @list_overhead
  max(@min_visible_items, available)
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex
git commit -m "feat(tui): add dimension calculation to project selector"
```

---

### Task 4.3: Update navigation to handle scrolling

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex:27-36`

**Step 1: Update navigate_down and navigate_up to adjust scroll**

Replace the navigation functions:

```elixir
def update(:navigate_down, state) do
  max_idx = max(0, length(state.recent) - 1)
  new_selected = min(state.selected + 1, max_idx)

  # Adjust scroll to keep selection visible
  visible = visible_items_count()
  new_scroll = if new_selected >= state.scroll_offset + visible do
    new_selected - visible + 1
  else
    state.scroll_offset
  end

  {%{state | selected: new_selected, scroll_offset: new_scroll}, []}
end

def update(:navigate_up, state) do
  new_selected = max(state.selected - 1, 0)

  # Adjust scroll to keep selection visible
  new_scroll = if new_selected < state.scroll_offset do
    new_selected
  else
    state.scroll_offset
  end

  {%{state | selected: new_selected, scroll_offset: new_scroll}, []}
end
```

**Step 2: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex
git commit -m "feat(tui): update project selector navigation with scroll"
```

---

### Task 4.4: Update project selector view with size-sensitive rendering

**Files:**
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex:178-193` (view function)
- Modify: `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex:195-211` (render_recent_list)

**Step 1: Update view function**

Replace the view function:

```elixir
def view(state) do
  {width, height} = terminal_dimensions()
  visible = visible_items_count()

  # Calculate padding to fill screen
  content_lines = @header_lines + @list_overhead + min(visible, length(state.recent)) + @footer_lines
  padding_lines = max(0, height - content_lines - 1)
  padding = List.duplicate(text("", nil), padding_lines)

  stack(:vertical, [
    text("Orchestrator TUI", Style.new(fg: :cyan, attrs: [:bold])),
    text(String.duplicate("-", width), Style.new(fg: :blue)),
    text("", nil),
    text("  Select a project:", Style.new(attrs: [:bold])),
    text("", nil),
    render_recent_list(state, visible),
    text("", nil),
    render_new_path_option(state),
    text("", nil),
    render_error(state)
  ] ++ padding ++ [
    text(String.duplicate("-", width), Style.new(fg: :blue)),
    render_footer(state)
  ])
end
```

**Step 2: Update render_recent_list to use scrolling**

Replace render_recent_list:

```elixir
defp render_recent_list(state, visible_count) do
  if state.recent == [] do
    text("  (no recent projects)", Style.new(fg: :white))
  else
    # Apply scroll offset and limit to visible count
    visible_items = state.recent
      |> Enum.drop(state.scroll_offset)
      |> Enum.take(visible_count)

    # Pad if needed
    padding_needed = max(0, visible_count - length(visible_items))

    items =
      visible_items
      |> Enum.with_index(state.scroll_offset)
      |> Enum.map(fn {project, idx} ->
        prefix = if idx == state.selected and not state.input_mode, do: "> ", else: "  "
        style = if idx == state.selected and not state.input_mode,
                  do: Style.new(fg: :green),
                  else: Style.new(fg: :white)
        text("#{prefix}#{project.path}", style)
      end)

    padding = List.duplicate(text("", nil), padding_needed)

    # Add scroll indicator if list is scrollable
    total = length(state.recent)
    scroll_indicator = if total > visible_count do
      end_idx = min(state.scroll_offset + visible_count, total)
      text("  [#{state.scroll_offset + 1}-#{end_idx}/#{total}]", Style.new(fg: :white))
    else
      text("", nil)
    end

    stack(:vertical, items ++ padding ++ [scroll_indicator])
  end
end
```

**Step 3: Compile and test**

```bash
mix compile
```

**Step 4: Commit**

```bash
git add apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex
git commit -m "feat(tui): size-sensitive project selector view with scrolling"
```

---

## Phase 5: Testing and Polish

### Task 5.1: Manual testing checklist

Test all screens at various terminal sizes:

**Project Selector:**
- [ ] Dividers span full terminal width
- [ ] Project list scrolls when many items
- [ ] Selection stays visible when navigating
- [ ] Scroll indicator shows when scrollable
- [ ] Layout stable during resize

**Dashboard:**
- [ ] Panels resize with terminal
- [ ] Left panels (agents/beads) use ~40% width
- [ ] Right panel (detail) uses ~60% width
- [ ] Panel heights adjust to terminal height
- [ ] Scroll indicators show when content overflows
- [ ] PgUp/PgDn scrolls active panel
- [ ] Footer stays visible at all sizes

**Chat (already implemented):**
- [ ] Verify still works correctly
- [ ] 70/30 split maintained
- [ ] Footer always visible

### Task 5.2: Final commit

```bash
git add -A
git commit -m "feat(tui): complete size-sensitive views implementation"
```

---

## Summary of Changes

| File | Changes |
|------|---------|
| `app.ex` | Dashboard layout constants, scroll state, dimension calculations, updated panel renderers |
| `project_selector.ex` | Scroll state, dimension calculation, scrolling navigation, size-sensitive view |

## Key Patterns Used

1. **Dimension calculation functions** - Single source of truth for layout math
2. **Scroll state tracking** - Per-panel scroll offsets in app state
3. **Content padding** - Fill available space for stable layouts
4. **Scroll indicators** - Show position when content overflows
5. **Scroll-aware navigation** - Keep selection visible as user navigates
