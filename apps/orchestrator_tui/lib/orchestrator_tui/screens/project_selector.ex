defmodule OrchestratorTui.Screens.ProjectSelector do
  @moduledoc """
  Project selector screen shown on startup when no path provided.
  """

  alias TermUI.Renderer.Style

  import TermUI.Component.Helpers, only: [text: 2, stack: 2]

  @separator_width 60

  defstruct [:recent, :selected, :input_mode, :input_buffer, :error, :completions, :completion_index, :completion_base]

  def init(opts) do
    %__MODULE__{
      recent: Keyword.get(opts, :recent, []),
      selected: 0,
      input_mode: false,
      input_buffer: "",
      error: nil,
      completions: [],
      completion_index: nil,
      completion_base: nil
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
    {%{state | input_buffer: state.input_buffer <> char, completions: [], completion_index: nil, completion_base: nil}, []}
  end

  def update(:backspace, state) do
    new_buffer = String.slice(state.input_buffer, 0..-2//1)
    {%{state | input_buffer: new_buffer, completions: [], completion_index: nil, completion_base: nil}, []}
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
          {%{state | input_buffer: new_buffer, completions: [], completion_index: nil, completion_base: nil}, []}

        {new_buffer, candidates} ->
          # Multiple completions - show them and store base directory
          base = state.input_buffer |> Path.expand() |> Path.dirname()
          {%{state | input_buffer: new_buffer, completions: candidates, completion_index: nil, completion_base: base}, []}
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
    next_index = case state.completion_index do
      nil -> 0
      idx -> rem(idx + 1, length(state.completions))
    end

    selected = Enum.at(state.completions, next_index)

    # Update input buffer to show the selected completion using stored base
    new_buffer = Path.join(state.completion_base, selected) <> "/"

    {%{state | input_buffer: new_buffer, completion_index: next_index}, []}
  end

  def view(state) do
    stack(:vertical, [
      text("Orchestrator TUI", Style.new(fg: :cyan, attrs: [:bold])),
      text(String.duplicate("-", @separator_width), Style.new(fg: :blue)),
      text("", nil),
      text("  Select a project:", Style.new(attrs: [:bold])),
      text("", nil),
      render_recent_list(state),
      text("", nil),
      render_new_path_option(state),
      text("", nil),
      render_error(state),
      text(String.duplicate("-", @separator_width), Style.new(fg: :blue)),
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
      elements = [
        text("  Enter path:", Style.new(fg: :yellow)),
        text("  > #{state.input_buffer}_", Style.new(fg: :green))
      ]

      elements = if state.completions != [] do
        elements ++ [render_completions(state)]
      else
        elements
      end

      stack(:vertical, elements)
    else
      text("  [n] New path...", Style.new(fg: :cyan))
    end
  end

  defp render_completions(state) do
    # Show up to 10 completions
    {shown, rest} = Enum.split(state.completions, 10)

    completion_texts =
      shown
      |> Enum.with_index()
      |> Enum.map(fn {name, idx} ->
        display = name <> "/"
        style = if idx == state.completion_index do
          Style.new(fg: :green, attrs: [:bold])
        else
          Style.new(fg: :white)
        end
        text(display, style)
      end)

    more_text = if rest != [] do
      [text("  (+#{length(rest)} more)", Style.new(fg: :white))]
    else
      []
    end

    stack(:horizontal, [text("  ", nil) | completion_texts ++ more_text])
  end

  defp render_error(%{error: nil}), do: text("", nil)
  defp render_error(%{error: error}) do
    text("  Error: #{error}", Style.new(fg: :red))
  end

  defp render_footer(state) do
    if state.input_mode do
      text("Enter:submit  Tab:complete  Esc:cancel", Style.new(fg: :cyan))
    else
      text("j/k:navigate  Enter:select  n:new path  q:quit", Style.new(fg: :cyan))
    end
  end
end
