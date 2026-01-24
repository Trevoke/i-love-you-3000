defmodule OrchestratorTui.Screens.ProjectSelector do
  @moduledoc """
  Project selector screen shown on startup when no path provided.
  """

  alias TermUI.Renderer.Style

  import TermUI.Component.Helpers, only: [text: 2, stack: 2]

  defstruct [
    :recent,
    :selected,
    :input_mode,
    :input_buffer,
    :error,
    :completions,
    :completion_index,
    :completion_base,
    :scroll_offset
  ]

  # Layout constants
  # Title + divider + blank
  @header_lines 3
  # Blank + divider + footer
  @footer_lines 3
  # "Select a project:" + blank + "New path" + blank
  @list_overhead 4
  @min_visible_items 3

  # Get terminal dimensions
  defp terminal_dimensions do
    cols =
      case :io.columns() do
        {:ok, c} -> max(40, c)
        _ -> 80
      end

    rows =
      case :io.rows() do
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

  def update(:navigate_down, state) do
    max_idx = max(0, length(state.recent) - 1)
    new_selected = min(state.selected + 1, max_idx)

    # Adjust scroll to keep selection visible
    visible = visible_items_count()

    new_scroll =
      if new_selected >= state.scroll_offset + visible do
        new_selected - visible + 1
      else
        state.scroll_offset
      end

    {%{state | selected: new_selected, scroll_offset: new_scroll}, []}
  end

  def update(:navigate_up, state) do
    new_selected = max(state.selected - 1, 0)

    # Adjust scroll to keep selection visible
    new_scroll =
      if new_selected < state.scroll_offset do
        new_selected
      else
        state.scroll_offset
      end

    {%{state | selected: new_selected, scroll_offset: new_scroll}, []}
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
    {%{
       state
       | input_buffer: state.input_buffer <> char,
         completions: [],
         completion_index: nil,
         completion_base: nil
     }, []}
  end

  def update(:backspace, state) do
    new_buffer = String.slice(state.input_buffer, 0..-2//1)

    {%{
       state
       | input_buffer: new_buffer,
         completions: [],
         completion_index: nil,
         completion_base: nil
     }, []}
  end

  def update(:tab_complete, state) do
    # If we already have completions showing, cycle through them
    if state.completions != [] do
      cycle_completion(state)
    else
      case complete_path(state.input_buffer) do
        {_new_buffer, []} ->
          # No completions found
          {state, []}

        {new_buffer, [_single]} ->
          # Single completion - just use it
          {%{
             state
             | input_buffer: new_buffer,
               completions: [],
               completion_index: nil,
               completion_base: nil
           }, []}

        {new_buffer, candidates} ->
          # Multiple completions - show them and store base directory
          base = state.input_buffer |> Path.expand() |> Path.dirname()

          {%{
             state
             | input_buffer: new_buffer,
               completions: candidates,
               completion_index: nil,
               completion_base: base
           }, []}
      end
    end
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

  # ============================================================================
  # Path Completion
  # ============================================================================

  defp complete_path(""), do: {"", []}

  defp complete_path(input) do
    # Expand ~ to home directory
    path = Path.expand(input)

    {parent, partial} =
      if String.ends_with?(input, "/") do
        {path, ""}
      else
        {Path.dirname(path), Path.basename(path)}
      end

    case File.ls(parent) do
      {:ok, entries} ->
        # Filter to directories matching the prefix
        candidates =
          entries
          |> Enum.filter(fn entry ->
            full_path = Path.join(parent, entry)
            String.starts_with?(entry, partial) and File.dir?(full_path)
          end)
          |> Enum.sort()

        case candidates do
          [] ->
            {input, []}

          [single] ->
            completed = Path.join(parent, single) <> "/"
            {completed, [single]}

          multiple ->
            # Find longest common prefix
            prefix = longest_common_prefix(multiple)
            completed = Path.join(parent, prefix)
            # Add trailing / if prefix is a complete directory name
            completed = if prefix in multiple, do: completed <> "/", else: completed
            {completed, multiple}
        end

      {:error, _} ->
        {input, []}
    end
  end

  defp longest_common_prefix([]), do: ""
  defp longest_common_prefix([single]), do: single

  defp longest_common_prefix([first | rest]) do
    Enum.reduce(rest, first, fn str, acc ->
      common_prefix(acc, str)
    end)
  end

  defp common_prefix(a, b) do
    a_chars = String.graphemes(a)
    b_chars = String.graphemes(b)

    a_chars
    |> Enum.zip(b_chars)
    |> Enum.take_while(fn {x, y} -> x == y end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.join()
  end

  defp cycle_completion(state) do
    next_index =
      case state.completion_index do
        nil -> 0
        idx -> rem(idx + 1, length(state.completions))
      end

    selected = Enum.at(state.completions, next_index)

    # Update input buffer to show the selected completion using stored base
    new_buffer = Path.join(state.completion_base, selected) <> "/"

    {%{state | input_buffer: new_buffer, completion_index: next_index}, []}
  end

  def view(state) do
    {width, height} = terminal_dimensions()
    visible = visible_items_count()

    # Calculate padding to fill screen
    content_lines =
      @header_lines + @list_overhead + min(visible, length(state.recent)) + @footer_lines

    padding_lines = max(0, height - content_lines - 1)
    padding = List.duplicate(text("", nil), padding_lines)

    # Pad text lines to full width to prevent old content bleeding through
    stack(
      :vertical,
      [
        text(
          String.pad_trailing("Orchestrator TUI", width),
          Style.new(fg: :cyan, attrs: [:bold])
        ),
        text(String.duplicate("-", width), Style.new(fg: :blue)),
        text(String.pad_trailing("", width), nil),
        text(String.pad_trailing("  Select a project:", width), Style.new(attrs: [:bold])),
        text(String.pad_trailing("", width), nil),
        render_recent_list(state, visible, width),
        text(String.pad_trailing("", width), nil),
        render_new_path_option(state, width),
        text(String.pad_trailing("", width), nil),
        render_error(state, width)
      ] ++
        padding ++
        [
          text(String.duplicate("-", width), Style.new(fg: :blue)),
          render_footer(state, width)
        ]
    )
  end

  defp render_recent_list(state, visible_count, width) do
    if state.recent == [] do
      text(String.pad_trailing("  (no recent projects)", width), Style.new(fg: :white))
    else
      # Apply scroll offset and limit to visible count
      visible_items =
        state.recent
        |> Enum.drop(state.scroll_offset)
        |> Enum.take(visible_count)

      # Pad if needed
      padding_needed = max(0, visible_count - length(visible_items))

      items =
        visible_items
        |> Enum.with_index(state.scroll_offset)
        |> Enum.map(fn {project, idx} ->
          prefix = if idx == state.selected and not state.input_mode, do: "> ", else: "  "

          style =
            if idx == state.selected and not state.input_mode,
              do: Style.new(fg: :green),
              else: Style.new(fg: :white)

          line = "#{prefix}#{project.path}"
          text(String.pad_trailing(line, width), style)
        end)

      padding = List.duplicate(text(String.pad_trailing("", width), nil), padding_needed)

      # Add scroll indicator if list is scrollable
      total = length(state.recent)

      scroll_indicator =
        if total > visible_count do
          end_idx = min(state.scroll_offset + visible_count, total)

          text(
            String.pad_trailing("  [#{state.scroll_offset + 1}-#{end_idx}/#{total}]", width),
            Style.new(fg: :white)
          )
        else
          text(String.pad_trailing("", width), nil)
        end

      stack(:vertical, items ++ padding ++ [scroll_indicator])
    end
  end

  defp render_new_path_option(state, width) do
    if state.input_mode do
      elements = [
        text(String.pad_trailing("  Enter path:", width), Style.new(fg: :yellow)),
        text(String.pad_trailing("  > #{state.input_buffer}_", width), Style.new(fg: :green))
      ]

      elements =
        if state.completions != [] do
          elements ++ [render_completions(state, width)]
        else
          elements
        end

      stack(:vertical, elements)
    else
      text(String.pad_trailing("  [n] New path...", width), Style.new(fg: :cyan))
    end
  end

  defp render_completions(state, width) do
    # Show up to 10 completions
    {shown, rest} = Enum.split(state.completions, 10)

    # Build completions line and pad to width
    completions_content = "  " <> Enum.map_join(shown, "  ", &(&1 <> "/"))

    completions_content =
      if rest != [],
        do: completions_content <> "  (+#{length(rest)} more)",
        else: completions_content

    text(String.pad_trailing(completions_content, width), Style.new(fg: :white))
  end

  defp render_error(%{error: nil}, width), do: text(String.pad_trailing("", width), nil)

  defp render_error(%{error: error}, width) do
    text(String.pad_trailing("  Error: #{error}", width), Style.new(fg: :red))
  end

  defp render_footer(state, width) do
    content =
      if state.input_mode do
        "Enter:submit  Tab:complete  Esc:cancel"
      else
        "j/k:navigate  Enter:select  n:new path  q:quit"
      end

    text(String.pad_trailing(content, width), Style.new(fg: :cyan))
  end
end
