defmodule OrchestratorTui.Screens.ProjectSelector do
  @moduledoc """
  Project selector screen shown on startup when no path provided.
  """

  alias TermUI.Renderer.Style

  import TermUI.Component.Helpers, only: [text: 2, stack: 2]

  @separator_width 60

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
