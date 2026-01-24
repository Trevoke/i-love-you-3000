defmodule OrchestratorTui.App do
  @moduledoc """
  Main TUI application module using term_ui Elm Architecture.

  This module implements the core TUI for the orchestrator, providing panels for:
  - Agents: List of running agents
  - Beads: Task tree
  - Detail: Selected agent output or bead details

  Supports multiple screens:
  - :project_selector - Initial screen for choosing project
  - :dashboard - Main monitoring view
  - :chat - Chat mode (coming soon)

  Key bindings:
  - Tab: Cycle between panels
  - j/k: Navigate up/down in lists
  - q: Quit the application
  """

  use TermUI.Elm

  alias TermUI.Event.Key
  alias TermUI.Event.Resize
  alias TermUI.Renderer.Style

  # Panel identifiers
  @panels [:agents, :beads, :detail]

  # Layout constants for chat screen
  # Header + divider
  @chat_header_lines 2
  # Divider + input + footer
  @chat_footer_lines 3
  # " | " between panes
  @chat_divider_width 3
  # Minimum pane width
  @pane_min_width 20
  # Minimum pane height
  @pane_min_height 5
  # Pane header + blank line
  @pane_header_lines 2

  # Layout constants for dashboard screen
  # Header + divider
  @dashboard_header_lines 2
  # Blank + divider + footer
  @dashboard_footer_lines 3
  # Left column percentage (agents + beads)
  @dashboard_left_width_pct 40
  # "  " between columns
  @dashboard_divider_width 2
  # Top + bottom border lines
  @panel_border_overhead 2
  # Minimum panel width
  @panel_min_width 20
  # Minimum panel height
  @panel_min_height 5

  defstruct [
    :screen,
    :project_path,
    :connection_status,
    :selector_state,
    :active_panel,
    :agents,
    :beads,
    :selected_agent,
    :selected_bead,
    :input_mode,
    :input_buffer,
    :conversation,
    :chat_input,
    :input_history,
    :history_index,
    :activity_log,
    :chat_focus,
    :conversation_scroll,
    :activity_scroll,
    :agents_scroll,
    :beads_scroll,
    :detail_scroll,
    :terminal_height,
    :terminal_width,
    :previous_screen
  ]

  @type panel :: :agents | :beads | :detail
  @type screen :: :project_selector | :dashboard | :chat

  @type t :: %__MODULE__{
          screen: screen(),
          project_path: String.t() | nil,
          connection_status: :disconnected | :connecting | :connected,
          selector_state: OrchestratorTui.Screens.ProjectSelector.t() | nil,
          active_panel: panel(),
          agents: list(map()),
          beads: list(map()),
          selected_agent: non_neg_integer() | nil,
          selected_bead: non_neg_integer() | nil,
          input_mode: boolean(),
          input_buffer: String.t(),
          conversation: list(map()),
          chat_input: String.t(),
          input_history: list(String.t()),
          history_index: non_neg_integer() | nil,
          activity_log: list(map()),
          chat_focus: :input | :conversation | :activity,
          conversation_scroll: non_neg_integer(),
          activity_scroll: non_neg_integer(),
          agents_scroll: non_neg_integer(),
          beads_scroll: non_neg_integer(),
          detail_scroll: non_neg_integer(),
          terminal_height: pos_integer(),
          terminal_width: pos_integer(),
          previous_screen: screen() | nil
        }

  # ============================================================================
  # Elm Architecture Callbacks
  # ============================================================================

  @impl true
  def init(opts) do
    # Install SIGWINCH handler for terminal resize events
    # (term_ui has the handler code but doesn't register for the signal)
    OrchestratorTui.SigwinchHandler.install()

    project_path = Keyword.get(opts, :project_path)

    if project_path do
      init_dashboard(project_path)
    else
      init_project_selector()
    end
  end

  defp init_project_selector do
    recent = OrchestratorTui.RecentProjects.list()
    {width, height} = get_initial_terminal_size()

    %__MODULE__{
      screen: :project_selector,
      project_path: nil,
      connection_status: :disconnected,
      selector_state: OrchestratorTui.Screens.ProjectSelector.init(recent: recent),
      active_panel: :agents,
      agents: [],
      beads: [],
      selected_agent: nil,
      selected_bead: nil,
      input_mode: false,
      input_buffer: "",
      conversation: [],
      chat_input: "",
      input_history: [],
      history_index: nil,
      activity_log: [],
      chat_focus: :input,
      conversation_scroll: 0,
      activity_scroll: 0,
      agents_scroll: 0,
      beads_scroll: 0,
      detail_scroll: 0,
      terminal_height: height,
      terminal_width: width,
      previous_screen: nil
    }
  end

  defp init_dashboard(project_path) do
    {width, height} = get_initial_terminal_size()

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
      input_buffer: "",
      conversation: [],
      chat_input: "",
      input_history: [],
      history_index: nil,
      activity_log: [],
      chat_focus: :input,
      conversation_scroll: 0,
      activity_scroll: 0,
      agents_scroll: 0,
      beads_scroll: 0,
      detail_scroll: 0,
      terminal_height: height,
      terminal_width: width,
      previous_screen: nil
    }
  end

  @impl true
  def event_to_msg(%Resize{width: width, height: height}, _state) do
    {:msg, {:resize, width, height}}
  end

  def event_to_msg(event, state) do
    case state.screen do
      :project_selector -> project_selector_event_to_msg(event, state)
      :dashboard -> dashboard_event_to_msg(event, state)
      :chat -> chat_event_to_msg(event, state)
    end
  end

  defp project_selector_event_to_msg(%Key{key: "q"}, _state), do: {:msg, :quit}

  defp project_selector_event_to_msg(%Key{key: "j"}, _state),
    do: {:msg, {:selector, :navigate_down}}

  defp project_selector_event_to_msg(%Key{key: :down}, _state),
    do: {:msg, {:selector, :navigate_down}}

  defp project_selector_event_to_msg(%Key{key: "k"}, _state),
    do: {:msg, {:selector, :navigate_up}}

  defp project_selector_event_to_msg(%Key{key: :up}, _state),
    do: {:msg, {:selector, :navigate_up}}

  defp project_selector_event_to_msg(%Key{key: :enter}, %{selector_state: %{input_mode: true}}),
    do: {:msg, {:selector, :submit_path}}

  defp project_selector_event_to_msg(%Key{key: :enter}, _state), do: {:msg, {:selector, :select}}

  defp project_selector_event_to_msg(%Key{key: "n"}, %{selector_state: %{input_mode: false}}),
    do: {:msg, {:selector, :new_path}}

  defp project_selector_event_to_msg(%Key{key: :escape}, _state),
    do: {:msg, {:selector, :cancel_input}}

  defp project_selector_event_to_msg(%Key{key: :backspace}, %{selector_state: %{input_mode: true}}),
       do: {:msg, {:selector, :backspace}}

  defp project_selector_event_to_msg(%Key{key: :tab}, %{selector_state: %{input_mode: true}}),
    do: {:msg, {:selector, :tab_complete}}

  defp project_selector_event_to_msg(%Key{key: char}, %{selector_state: %{input_mode: true}})
       when is_binary(char) and byte_size(char) == 1 do
    {:msg, {:selector, {:input_char, char}}}
  end

  defp project_selector_event_to_msg(_event, _state), do: :ignore

  defp dashboard_event_to_msg(%Key{key: "q"}, %{input_mode: false}), do: {:msg, :quit}
  defp dashboard_event_to_msg(%Key{key: :tab}, %{input_mode: false}), do: {:msg, :cycle_panel}
  defp dashboard_event_to_msg(%Key{key: "j"}, %{input_mode: false}), do: {:msg, :navigate_down}
  defp dashboard_event_to_msg(%Key{key: :down}, %{input_mode: false}), do: {:msg, :navigate_down}
  defp dashboard_event_to_msg(%Key{key: "k"}, %{input_mode: false}), do: {:msg, :navigate_up}
  defp dashboard_event_to_msg(%Key{key: :up}, %{input_mode: false}), do: {:msg, :navigate_up}
  defp dashboard_event_to_msg(%Key{key: :enter}, %{input_mode: false}), do: {:msg, :select_item}
  defp dashboard_event_to_msg(%Key{key: "c"}, _state), do: {:msg, :enter_chat}
  defp dashboard_event_to_msg(%Key{key: "s"}, _state), do: {:msg, :start_swarm}
  defp dashboard_event_to_msg(%Key{key: "x"}, _state), do: {:msg, :stop_selected}
  defp dashboard_event_to_msg(%Key{key: "r"}, _state), do: {:msg, :refresh_beads}
  defp dashboard_event_to_msg(%Key{key: :page_up}, _state), do: {:msg, :dashboard_scroll_up}
  defp dashboard_event_to_msg(%Key{key: :page_down}, _state), do: {:msg, :dashboard_scroll_down}
  defp dashboard_event_to_msg(_event, _state), do: :ignore

  defp chat_event_to_msg(%Key{key: :escape}, _state), do: {:msg, :exit_chat}
  defp chat_event_to_msg(%Key{key: :tab}, _state), do: {:msg, :toggle_chat_focus}
  defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :input}), do: {:msg, :send_chat_message}

  defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :activity}),
    do: {:msg, :toggle_activity_expand}

  defp chat_event_to_msg(%Key{key: :up}, %{chat_focus: :input}), do: {:msg, :history_prev}
  defp chat_event_to_msg(%Key{key: :down}, %{chat_focus: :input}), do: {:msg, :history_next}

  defp chat_event_to_msg(%Key{key: :backspace}, %{chat_focus: :input}),
    do: {:msg, :chat_backspace}

  defp chat_event_to_msg(%Key{key: char}, %{chat_focus: :input})
       when is_binary(char) and byte_size(char) == 1 do
    {:msg, {:chat_input, char}}
  end

  defp chat_event_to_msg(%Key{key: :page_up}, _state), do: {:msg, :scroll_up}
  defp chat_event_to_msg(%Key{key: :page_down}, _state), do: {:msg, :scroll_down}

  defp chat_event_to_msg(_event, _state), do: :ignore

  @impl true
  def update(:quit, state) do
    {state, [:quit]}
  end

  def update({:selector, msg}, state) do
    alias OrchestratorTui.Screens.ProjectSelector

    {new_selector_state, effects} = ProjectSelector.update(msg, state.selector_state)
    state = %{state | selector_state: new_selector_state}

    # Handle effects from selector
    Enum.reduce(effects, {state, []}, fn
      {:project_selected, path}, {s, effs} ->
        new_state = %{
          s
          | screen: :dashboard,
            project_path: path,
            connection_status: :connecting
        }

        OrchestratorTui.RecentProjects.add(path)
        # Register this process (the Runtime) to receive connection messages
        OrchestratorTui.Connection.set_app_pid(self())
        OrchestratorTui.Connection.connect(path)
        {new_state, effs}

      _, acc ->
        acc
    end)
  end

  def update(:exit_chat, state) do
    {%{state | screen: :dashboard}, []}
  end

  def update(:enter_chat, state) do
    {%{state | screen: :chat}, []}
  end

  def update(:toggle_chat_focus, state) do
    new_focus =
      case state.chat_focus do
        :input -> :conversation
        :conversation -> :activity
        :activity -> :input
      end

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

      new_state = %{
        state
        | conversation: new_conversation,
          chat_input: "",
          input_history: new_history,
          history_index: nil
      }

      # Send to backend
      OrchestratorTui.Connection.send_chat(message)
      {new_state, []}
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
      nil ->
        {state, []}

      0 ->
        {%{state | chat_input: "", history_index: nil}, []}

      idx ->
        new_idx = idx - 1
        msg = Enum.at(state.input_history, new_idx)
        {%{state | chat_input: msg, history_index: new_idx}, []}
    end
  end

  def update(:toggle_activity_expand, state) do
    # For now, no-op until we have activity selection
    {state, []}
  end

  def update(:start_swarm, state) do
    OrchestratorTui.Connection.start_swarm()
    {state, []}
  end

  def update(:stop_selected, state) do
    case state.selected_agent do
      nil ->
        {state, []}

      idx ->
        case Enum.at(state.agents, idx) do
          nil ->
            {state, []}

          agent ->
            OrchestratorTui.Connection.stop_agent(agent.id)
            {state, []}
        end
    end
  end

  def update(:refresh_beads, state) do
    # Will send to backend later
    {state, []}
  end

  def update(:cycle_panel, state) do
    current_index = Enum.find_index(@panels, &(&1 == state.active_panel))
    next_index = rem(current_index + 1, length(@panels))
    next_panel = Enum.at(@panels, next_index)
    {%{state | active_panel: next_panel}, []}
  end

  def update(:navigate_down, state) do
    new_state = navigate(state, :down)
    {new_state, []}
  end

  def update(:navigate_up, state) do
    new_state = navigate(state, :up)
    {new_state, []}
  end

  def update(:select_item, state) do
    # For now, just acknowledge selection - will be expanded later
    {state, []}
  end

  def update({:agents_updated, agents}, state) do
    selected = if length(agents) > 0, do: 0, else: nil
    {%{state | agents: agents, selected_agent: selected}, []}
  end

  def update({:beads_updated, beads}, state) do
    selected = if length(beads) > 0, do: 0, else: nil
    {%{state | beads: beads, selected_bead: selected}, []}
  end

  def update({:connection_status, status}, state) do
    {%{state | connection_status: status}, []}
  end

  def update({:initial_state, %{"beads" => beads, "agents" => agents}}, state) do
    # Normalize agents to use atom keys
    normalized_agents = Enum.map(agents, &normalize_agent/1)
    {%{state | beads: beads, agents: normalized_agents}, []}
  end

  def update({:chat_response, content}, state) do
    new_conversation = state.conversation ++ [%{role: :lead, content: content}]
    {%{state | conversation: new_conversation}, []}
  end

  def update({:agent_output, payload}, state) do
    # Claude's NDJSON output is nested under "output" key
    output = payload["output"] || %{}

    activity = %{
      action: format_claude_output(output),
      detail: get_output_detail(output),
      expanded: false
    }

    new_log = state.activity_log ++ [activity]

    # Auto-scroll activity to bottom
    new_activity_scroll = length(new_log) - 1

    # Also add assistant text responses to conversation
    new_conversation =
      case extract_assistant_text(output) do
        nil -> state.conversation
        text -> state.conversation ++ [%{role: :assistant, content: text}]
      end

    # Auto-scroll conversation if new message added
    new_conv_scroll =
      if new_conversation != state.conversation do
        # Rough scroll to bottom
        max(0, length(new_conversation) * 2 - 10)
      else
        state.conversation_scroll
      end

    {%{
       state
       | activity_log: new_log,
         conversation: new_conversation,
         activity_scroll: new_activity_scroll,
         conversation_scroll: new_conv_scroll
     }, []}
  end

  def update({:agent_spawned, payload}, state) do
    agent = %{
      id: payload["agent_id"],
      type: payload["type"],
      status: "running",
      name: "#{payload["type"]} #{payload["agent_id"]}"
    }

    new_agents = state.agents ++ [agent]
    selected = if state.selected_agent == nil, do: 0, else: state.selected_agent
    {%{state | agents: new_agents, selected_agent: selected}, []}
  end

  def update({:agent_stopped, payload}, state) do
    agent_id = payload["agent_id"]
    new_agents = Enum.reject(state.agents, &(&1.id == agent_id))

    # Adjust selection if needed
    selected =
      cond do
        new_agents == [] -> nil
        state.selected_agent == nil -> nil
        state.selected_agent >= length(new_agents) -> max(0, length(new_agents) - 1)
        true -> state.selected_agent
      end

    {%{state | agents: new_agents, selected_agent: selected}, []}
  end

  def update({:resize, width, height}, state) do
    # Workaround for term_ui bug: after resize, the screen is cleared but the
    # previous buffer still has content. The diff only outputs changed cells,
    # leaving unchanged areas blank. Fix by clearing the previous buffer to
    # force a full redraw.
    try do
      previous_buffer = TermUI.Renderer.BufferManager.get_previous_buffer()
      TermUI.Renderer.Buffer.clear(previous_buffer)
    rescue
      _ -> :ok
    end

    {%{state | terminal_width: width, terminal_height: height}, []}
  end

  def update(:scroll_up, state) do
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

  def update(:scroll_down, state) do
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

  # Dashboard scroll - Page Up
  def update(:dashboard_scroll_up, state) do
    new_state =
      case state.active_panel do
        :agents -> %{state | agents_scroll: max(0, state.agents_scroll - 5)}
        :beads -> %{state | beads_scroll: max(0, state.beads_scroll - 5)}
        :detail -> %{state | detail_scroll: max(0, state.detail_scroll - 5)}
      end

    {new_state, []}
  end

  # Dashboard scroll - Page Down
  def update(:dashboard_scroll_down, state) do
    new_state =
      case state.active_panel do
        :agents -> %{state | agents_scroll: state.agents_scroll + 5}
        :beads -> %{state | beads_scroll: state.beads_scroll + 5}
        :detail -> %{state | detail_scroll: state.detail_scroll + 5}
      end

    {new_state, []}
  end

  def update(_msg, state) do
    {state, []}
  end

  defp normalize_agent(agent) when is_map(agent) do
    %{
      id: agent["id"] || agent[:id],
      type: agent["type"] || agent[:type],
      status: agent["status"] || agent[:status] || "running",
      name: agent["name"] || agent[:name] || "#{agent["type"]} #{agent["id"]}"
    }
  end

  defp format_claude_output(%{"type" => "system", "subtype" => subtype}), do: "System: #{subtype}"

  defp format_claude_output(%{"type" => "assistant", "message" => msg}) do
    content = get_in(msg, ["content"]) || []

    case content do
      [%{"type" => "text", "text" => text} | _] -> "Assistant: #{String.slice(text, 0, 50)}..."
      [%{"type" => "tool_use", "name" => name} | _] -> "Tool: #{name}"
      _ -> "Assistant response"
    end
  end

  defp format_claude_output(%{"type" => "result", "subtype" => subtype}), do: "Result: #{subtype}"
  defp format_claude_output(%{"type" => type}), do: "#{type}"
  defp format_claude_output(_), do: "Unknown"

  defp get_output_detail(%{"type" => "assistant", "message" => msg}) do
    content = get_in(msg, ["content"]) || []

    case content do
      [%{"type" => "text", "text" => text} | _] -> text
      _ -> nil
    end
  end

  defp get_output_detail(_), do: nil

  # Extract text from assistant messages for conversation panel
  defp extract_assistant_text(%{"type" => "assistant", "message" => msg}) do
    content = get_in(msg, ["content"]) || []
    # Collect all text blocks from the message
    texts = for %{"type" => "text", "text" => text} <- content, do: text

    case texts do
      [] -> nil
      _ -> Enum.join(texts, "\n")
    end
  end

  # Also extract final result text
  defp extract_assistant_text(%{"type" => "result", "result" => result_text})
       when is_binary(result_text) do
    result_text
  end

  defp extract_assistant_text(_), do: nil

  # Handle info messages forwarded from Runtime (for Connection messages)
  def handle_info(msg, state) do
    update(msg, state)
  end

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

  # ============================================================================
  # Private Functions - View Components
  # ============================================================================

  defp render_dashboard(state) do
    divider_width = max(20, state.terminal_width)

    # Calculate panel dimensions
    {left_width, right_width, panel_height} = dashboard_pane_dimensions(state)
    {agents_visible, beads_visible} = dashboard_left_panel_heights(panel_height)

    # Detail panel gets full height minus title line and borders
    detail_visible = max(2, panel_height - @panel_border_overhead - 1)

    # Calculate spacer width to fill remaining terminal width
    spacer_width = max(2, state.terminal_width - left_width - right_width)

    # Build spacer column as vertical stack to match panel heights
    # Total left height = agents title + agents panel + gap + beads title + beads panel
    left_column_height = 1 + (agents_visible + 2) + 1 + 1 + (beads_visible + 2)

    spacer_column =
      Enum.map(1..left_column_height, fn _ ->
        text(String.duplicate(" ", spacer_width), nil)
      end)

    # Calculate padding to fill terminal height
    # Used rows: header(1) + divider(1) + panels(left_column_height) + spacer(1) + divider(1) + footer(1)
    used_rows = 1 + 1 + left_column_height + 1 + 1 + 1
    padding_rows = max(0, state.terminal_height - used_rows)

    padding =
      Enum.map(1..max(1, padding_rows), fn _ ->
        text(String.pad_trailing("", state.terminal_width), nil)
      end)

    stack(
      :vertical,
      [
        # Header with status bar
        render_header(state),
        text(String.duplicate("-", divider_width), Style.new(fg: :blue)),

        # Main content area - side by side panels
        stack(:horizontal, [
          # Left column (Agents + Beads stacked vertically)
          stack(:vertical, [
            render_agents_panel(state, left_width, agents_visible),
            text(String.pad_trailing("", left_width), nil),
            render_beads_panel(state, left_width, beads_visible)
          ]),
          # Spacer column - must be multi-line to match panel height
          stack(:vertical, spacer_column),
          # Right column (Detail panel)
          render_detail_panel(state, right_width, detail_visible)
        ]),

        # Footer with key hints
        text(String.pad_trailing("", state.terminal_width), nil),
        text(String.duplicate("-", divider_width), Style.new(fg: :blue)),
        render_dashboard_footer(state)
      ] ++ padding
    )
  end

  defp render_header(state) do
    status_text =
      case state.connection_status do
        :connected -> "[connected]"
        :disconnected -> "[disconnected]"
        :connecting -> "[connecting...]"
      end

    project_name =
      if state.project_path do
        Path.basename(state.project_path)
      else
        "no project"
      end

    # Build header as single padded line to prevent old content bleeding through
    header_content = "Orchestrator TUI              #{status_text} project: #{project_name}"
    padded = String.pad_trailing(header_content, state.terminal_width)
    text(padded, Style.new(fg: :cyan, attrs: [:bold]))
  end

  defp render_dashboard_footer(state) do
    footer_content = "c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  PgUp/PgDn:scroll  q:quit"
    padded = String.pad_trailing(footer_content, state.terminal_width)
    text(padded, Style.new(fg: :cyan))
  end

  defp render_chat(state) do
    divider_width = max(20, state.terminal_width)

    stack(:vertical, [
      # Header
      render_chat_header(state),
      text(String.duplicate("-", divider_width), Style.new(fg: :blue)),

      # Main content - conversation and activity side by side
      stack(:horizontal, [
        render_conversation_panel(state),
        text(" | ", Style.new(fg: :blue)),
        render_activity_panel(state)
      ]),

      # Input line
      text(String.duplicate("-", divider_width), Style.new(fg: :blue)),
      render_chat_input(state),

      # Footer
      render_chat_footer(state)
    ])
  end

  defp render_chat_header(state) do
    status_text =
      case state.connection_status do
        :connected -> "[connected]"
        :disconnected -> "[disconnected]"
        :connecting -> "[connecting...]"
      end

    project_name = Path.basename(state.project_path || "")

    # Build header as single padded line to prevent old content bleeding through
    header_content = "Chat: lead                    #{status_text} project: #{project_name}"
    padded = String.pad_trailing(header_content, state.terminal_width)
    text(padded, Style.new(fg: :cyan, attrs: [:bold]))
  end

  defp render_conversation_panel(state) do
    {conversation_width, _activity_width, visible_lines} = chat_pane_dimensions(state)
    pane_width = conversation_width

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
        wrap_text(content, pane_width)
        |> Enum.map(fn line -> {line, color} end)
      end)

    # Clamp scroll to valid range
    max_scroll = max(0, length(messages) - visible_lines)
    effective_scroll = min(state.conversation_scroll, max_scroll)

    # Apply scroll offset
    visible_messages =
      messages
      |> Enum.drop(effective_scroll)
      |> Enum.take(visible_lines)
      |> Enum.map(fn {line, color} -> text(line, Style.new(fg: color)) end)

    content =
      if visible_messages == [] do
        [text("(no messages yet)", Style.new(fg: :white))]
      else
        visible_messages
      end

    # Pad content to fill visible_lines to ensure consistent panel height
    padding_needed = max(0, visible_lines - length(content))
    padded_content = content ++ List.duplicate(text("", nil), padding_needed)

    total_lines = length(messages)

    scroll_indicator =
      if total_lines > visible_lines do
        " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, total_lines)}/#{total_lines}]"
      else
        ""
      end

    header_style =
      if state.chat_focus == :conversation do
        Style.new(fg: :cyan, attrs: [:bold, :underline])
      else
        Style.new(fg: :cyan, attrs: [:bold])
      end

    stack(:vertical, [
      text("Conversation#{scroll_indicator}", header_style),
      text("", nil)
      | padded_content
    ])
  end

  # Word-wrap text to fit within width, breaking at word boundaries
  defp wrap_text(text, width) when width > 0 do
    text
    |> String.split("\n")
    |> Enum.flat_map(&wrap_line(&1, width))
  end

  defp wrap_text(text, _width), do: [text]

  defp wrap_line("", _width), do: [""]

  defp wrap_line(line, width) do
    words = String.split(line, ~r/\s+/, trim: false)
    wrap_words(words, width, [], "")
  end

  defp wrap_words([], _width, lines, current) do
    Enum.reverse([current | lines])
    |> Enum.reject(&(&1 == ""))
    |> case do
      [] -> [""]
      result -> result
    end
  end

  defp wrap_words([word | rest], width, lines, current) do
    word_len = String.length(word)
    current_len = String.length(current)

    cond do
      # Empty current line - start with this word
      current == "" ->
        if word_len > width do
          # Word is longer than width - force break it
          {first, remainder} = force_break_word(word, width)
          wrap_words([remainder | rest], width, [first | lines], "")
        else
          wrap_words(rest, width, lines, word)
        end

      # Word fits on current line
      current_len + 1 + word_len <= width ->
        wrap_words(rest, width, lines, current <> " " <> word)

      # Word doesn't fit - start new line
      true ->
        if word_len > width do
          {first, remainder} = force_break_word(word, width)
          wrap_words([remainder | rest], width, [first, current | lines], "")
        else
          wrap_words(rest, width, [current | lines], word)
        end
    end
  end

  defp force_break_word(word, width) do
    {String.slice(word, 0, width), String.slice(word, width..-1//1)}
  end

  # Calculate chat pane dimensions based on terminal size
  # Returns {conversation_width, activity_width, visible_lines}
  defp chat_pane_dimensions(state) do
    # Available height for content (minus header/footer overhead)
    total_overhead = @chat_header_lines + @chat_footer_lines
    pane_height = max(@pane_min_height, state.terminal_height - total_overhead)
    visible_lines = pane_height - @pane_header_lines

    # Split width 70/30 between conversation (left) and activity (right)
    available_width = state.terminal_width - @chat_divider_width
    conversation_width = max(@pane_min_width, div(available_width * 70, 100))
    activity_width = max(@pane_min_width, available_width - conversation_width)

    {conversation_width, activity_width, visible_lines}
  end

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
    # 2 panels + gap
    panels_overhead = 2 * (@panel_border_overhead + 1) + 1
    content_height = max(4, total_height - panels_overhead)

    agents_visible = max(2, div(content_height * 40, 100))
    beads_visible = max(2, content_height - agents_visible)

    {agents_visible, beads_visible}
  end

  # Get terminal size at startup, returns {width, height}
  # Uses :io directly to avoid GenServer timing issues
  defp get_initial_terminal_size do
    cols =
      case :io.columns() do
        {:ok, c} -> c
        _ -> 80
      end

    rows =
      case :io.rows() do
        {:ok, r} -> r
        _ -> 24
      end

    {cols, rows}
  end

  defp render_activity_panel(state) do
    {_conversation_width, activity_width, visible_lines} = chat_pane_dimensions(state)
    pane_width = activity_width

    activities =
      state.activity_log
      |> Enum.flat_map(fn activity ->
        prefix = if activity.expanded, do: "v ", else: "> "

        action_lines =
          wrap_text("#{prefix}#{activity.action}", pane_width)
          |> Enum.map(fn line -> {line, :yellow} end)

        detail_lines =
          if activity.expanded and activity.detail do
            wrap_text("  #{activity.detail}", pane_width)
            |> Enum.map(fn line -> {line, :white} end)
          else
            []
          end

        action_lines ++ detail_lines
      end)

    # Clamp scroll to valid range
    max_scroll = max(0, length(activities) - visible_lines)
    effective_scroll = min(state.activity_scroll, max_scroll)

    # Apply scroll offset
    visible_activities =
      activities
      |> Enum.drop(effective_scroll)
      |> Enum.take(visible_lines)
      |> Enum.map(fn {line, color} -> text(line, Style.new(fg: color)) end)

    content =
      if visible_activities == [] do
        [text("(no activity)", Style.new(fg: :white))]
      else
        visible_activities
      end

    # Pad content to fill visible_lines to ensure consistent panel height
    padding_needed = max(0, visible_lines - length(content))
    padded_content = content ++ List.duplicate(text("", nil), padding_needed)

    total_lines = length(activities)

    scroll_indicator =
      if total_lines > visible_lines do
        " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, total_lines)}/#{total_lines}]"
      else
        ""
      end

    header_style =
      if state.chat_focus == :activity do
        Style.new(fg: :cyan, attrs: [:bold, :underline])
      else
        Style.new(fg: :cyan, attrs: [:bold])
      end

    stack(:vertical, [
      text("Agent Activity#{scroll_indicator}", header_style),
      text("", nil)
      | padded_content
    ])
  end

  defp render_chat_input(state) do
    text("> #{state.chat_input}_", Style.new(fg: :green))
  end

  defp render_chat_footer(state) do
    footer_content = "Enter:send  Esc:dashboard  Tab:focus  PgUp/PgDn:scroll"
    padded = String.pad_trailing(footer_content, state.terminal_width)
    text(padded, Style.new(fg: :cyan))
  end

  # ============================================================================
  # Private Functions - Navigation
  # ============================================================================

  defp navigate(%{active_panel: :agents} = state, direction) do
    new_selected = navigate_list(state.agents, state.selected_agent, direction)
    %{state | selected_agent: new_selected}
  end

  defp navigate(%{active_panel: :beads} = state, direction) do
    new_selected = navigate_list(state.beads, state.selected_bead, direction)
    %{state | selected_bead: new_selected}
  end

  defp navigate(state, _direction), do: state

  defp navigate_list([], _current, _direction), do: nil
  defp navigate_list(_list, nil, _direction), do: 0

  defp navigate_list(list, current, :down) do
    max_index = length(list) - 1
    min(current + 1, max_index)
  end

  defp navigate_list(_list, current, :up) do
    max(current - 1, 0)
  end

  # ============================================================================
  # Private Functions - Panel Rendering
  # ============================================================================

  defp render_agents_panel(state, width, visible_lines) do
    is_active = state.active_panel == :agents
    border_style = if is_active, do: Style.new(fg: :green), else: Style.new(fg: :white)

    title_style =
      if is_active, do: Style.new(fg: :green, attrs: [:bold]), else: Style.new(fg: :white)

    # Active indicator in title
    title = if is_active, do: "[Agents] *", else: "[Agents]"
    # Pass inner width for truncation
    items = format_agent_items(state, width - 2)

    stack(:vertical, [
      text(String.pad_trailing(title, width), title_style),
      render_bordered_list(
        items,
        border_style,
        is_active,
        width,
        visible_lines,
        state.agents_scroll
      )
    ])
  end

  defp render_beads_panel(state, width, visible_lines) do
    is_active = state.active_panel == :beads
    border_style = if is_active, do: Style.new(fg: :yellow), else: Style.new(fg: :white)

    title_style =
      if is_active, do: Style.new(fg: :yellow, attrs: [:bold]), else: Style.new(fg: :white)

    # Active indicator in title
    title = if is_active, do: "[Beads] *", else: "[Beads]"
    items = format_bead_items(state, width - 2)

    stack(:vertical, [
      text(String.pad_trailing(title, width), title_style),
      render_bordered_list(
        items,
        border_style,
        is_active,
        width,
        visible_lines,
        state.beads_scroll
      )
    ])
  end

  defp render_detail_panel(state, width, visible_lines) do
    is_active = state.active_panel == :detail
    border_style = if is_active, do: Style.new(fg: :magenta), else: Style.new(fg: :white)

    title_style =
      if is_active, do: Style.new(fg: :magenta, attrs: [:bold]), else: Style.new(fg: :white)

    # Active indicator in title
    title = if is_active, do: "[Detail] *", else: "[Detail]"
    content = build_detail_content(state)

    stack(:vertical, [
      text(String.pad_trailing(title, width), title_style),
      render_bordered_content(content, border_style, width, visible_lines, state.detail_scroll)
    ])
  end

  defp render_bordered_list(items, style, is_active, width, visible_lines, scroll_offset) do
    border_char = if is_active, do: "=", else: "-"
    # Account for | borders
    inner_width = width - 2

    # Clamp scroll to valid range
    max_scroll = max(0, length(items) - visible_lines)
    effective_scroll = min(scroll_offset, max_scroll)

    # Get visible items
    visible_items =
      items
      |> Enum.drop(effective_scroll)
      |> Enum.take(visible_lines)

    # Pad to fill visible_lines
    padding_needed = max(0, visible_lines - length(visible_items))
    padded_items = visible_items ++ List.duplicate("", padding_needed)

    top = "+" <> String.duplicate(border_char, inner_width) <> "+"
    bottom = "+" <> String.duplicate(border_char, inner_width) <> "+"

    # Add scroll indicator to bottom border if scrollable
    bottom =
      if length(items) > visible_lines do
        indicator =
          " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, length(items))}/#{length(items)}] "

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

  defp render_bordered_content(content, style, width, visible_lines, scroll_offset) do
    # Account for | borders
    inner_width = width - 2

    # Split content and wrap lines
    lines =
      content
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
    visible_content =
      lines
      |> Enum.drop(effective_scroll)
      |> Enum.take(visible_lines)

    # Pad to fill visible_lines
    padding_needed = max(0, visible_lines - length(visible_content))
    padded_content = visible_content ++ List.duplicate("", padding_needed)

    top = "+" <> String.duplicate("-", inner_width) <> "+"
    bottom = "+" <> String.duplicate("-", inner_width) <> "+"

    # Add scroll indicator if scrollable
    bottom =
      if length(lines) > visible_lines do
        indicator =
          " [#{effective_scroll + 1}-#{min(effective_scroll + visible_lines, length(lines))}/#{length(lines)}] "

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

  defp build_detail_content(state) do
    case state.active_panel do
      :agents ->
        if state.selected_agent && length(state.agents) > 0 do
          agent = Enum.at(state.agents, state.selected_agent)
          format_agent_detail(agent)
        else
          "Select an agent to view details"
        end

      :beads ->
        if state.selected_bead && length(state.beads) > 0 do
          bead = Enum.at(state.beads, state.selected_bead)
          format_bead_detail(bead)
        else
          "Select a bead to view details"
        end

      :detail ->
        "Detail panel\n\nPress Tab to switch panels\n\nKeys:\n  j/k - Navigate\n  Tab - Switch panels\n  q - Quit"
    end
  end

  defp format_agent_detail(nil), do: "No agent selected"

  defp format_agent_detail(agent) do
    """
    Agent: #{agent[:name] || "Unknown"}
    ID: #{agent[:id] || "N/A"}
    Status: #{agent[:status] || "unknown"}

    #{agent[:output] || "(no output)"}
    """
  end

  defp format_bead_detail(nil), do: "No bead selected"

  defp format_bead_detail(bead) do
    """
    Bead: #{bead[:name] || "Unknown"}
    ID: #{bead[:id] || "N/A"}
    Status: #{bead[:status] || "pending"}
    Started: #{bead[:started_at] || "N/A"}

    #{bead[:description] || "(no description)"}
    """
  end
end
