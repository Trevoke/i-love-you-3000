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
  alias TermUI.Renderer.Style

  # Panel identifiers
  @panels [:agents, :beads, :detail]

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
    :chat_focus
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
          chat_focus: :input | :activity
        }

  # ============================================================================
  # Elm Architecture Callbacks
  # ============================================================================

  @impl true
  def init(opts) do
    project_path = Keyword.get(opts, :project_path)

    if project_path do
      init_dashboard(project_path)
    else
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
      chat_focus: :input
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
      input_buffer: "",
      conversation: [],
      chat_input: "",
      input_history: [],
      history_index: nil,
      activity_log: [],
      chat_focus: :input
    }
  end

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

  defp project_selector_event_to_msg(%Key{key: :enter}, %{selector_state: %{input_mode: true}}),
    do: {:msg, {:selector, :submit_path}}

  defp project_selector_event_to_msg(%Key{key: :enter}, _state), do: {:msg, {:selector, :select}}

  defp project_selector_event_to_msg(%Key{key: "n"}, %{selector_state: %{input_mode: false}}),
    do: {:msg, {:selector, :new_path}}

  defp project_selector_event_to_msg(%Key{key: :escape}, _state), do: {:msg, {:selector, :cancel_input}}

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
  defp dashboard_event_to_msg(_event, _state), do: :ignore

  defp chat_event_to_msg(%Key{key: :escape}, _state), do: {:msg, :exit_chat}
  defp chat_event_to_msg(%Key{key: :tab}, _state), do: {:msg, :toggle_chat_focus}
  defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :input}), do: {:msg, :send_chat_message}
  defp chat_event_to_msg(%Key{key: :enter}, %{chat_focus: :activity}), do: {:msg, :toggle_activity_expand}
  defp chat_event_to_msg(%Key{key: :up}, %{chat_focus: :input}), do: {:msg, :history_prev}
  defp chat_event_to_msg(%Key{key: :down}, %{chat_focus: :input}), do: {:msg, :history_next}
  defp chat_event_to_msg(%Key{key: :backspace}, %{chat_focus: :input}), do: {:msg, :chat_backspace}

  defp chat_event_to_msg(%Key{key: char}, %{chat_focus: :input})
       when is_binary(char) and byte_size(char) == 1 do
    {:msg, {:chat_input, char}}
  end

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

      new_state = %{
        state
        | conversation: new_conversation,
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

  def update({:agent_spawned, _payload}, state) do
    # Will be handled when we have agent list updates
    {state, []}
  end

  def update({:agent_stopped, _payload}, state) do
    # Will be handled when we have agent list updates
    {state, []}
  end

  def update(_msg, state) do
    {state, []}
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
    stack(:vertical, [
      # Header with status bar
      render_header(state),
      text(String.duplicate("-", 60), Style.new(fg: :blue)),

      # Main content area - side by side panels
      stack(:horizontal, [
        # Left column (Agents + Beads stacked vertically)
        stack(:vertical, [
          render_agents_panel(state),
          text("", nil),
          render_beads_panel(state)
        ]),
        text("  ", nil),
        # Right column (Detail panel)
        render_detail_panel(state)
      ]),

      # Footer with key hints
      text("", nil),
      text(String.duplicate("-", 60), Style.new(fg: :blue)),
      render_dashboard_footer(state)
    ])
  end

  defp render_header(state) do
    status =
      case state.connection_status do
        :connected -> text("[connected]", Style.new(fg: :green))
        :disconnected -> text("[disconnected]", Style.new(fg: :red))
        :connecting -> text("[connecting...]", Style.new(fg: :yellow))
      end

    project_name =
      if state.project_path do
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

  defp render_dashboard_footer(_state) do
    text("c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  q:quit", Style.new(fg: :cyan))
  end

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
    status =
      case state.connection_status do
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

    content =
      if messages == [] do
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
        prefix = if activity.expanded, do: "v ", else: "> "
        lines = [text("#{prefix}#{activity.action}", Style.new(fg: :yellow))]

        if activity.expanded and activity.detail do
          lines ++ [text("  #{activity.detail}", Style.new(fg: :white))]
        else
          lines
        end
      end)
      |> List.flatten()

    content =
      if activities == [] do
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
    text("Enter:send  Esc:dashboard  Tab:focus  up/down:history", Style.new(fg: :cyan))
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

  defp render_agents_panel(state) do
    is_active = state.active_panel == :agents
    border_style = if is_active, do: Style.new(fg: :green), else: Style.new(fg: :white)
    title_style = if is_active, do: Style.new(fg: :green, attrs: [:bold]), else: Style.new(fg: :white)

    items = format_agent_items(state)

    stack(:vertical, [
      text("[Agents]", title_style),
      render_bordered_list(items, border_style, is_active)
    ])
  end

  defp render_beads_panel(state) do
    is_active = state.active_panel == :beads
    border_style = if is_active, do: Style.new(fg: :yellow), else: Style.new(fg: :white)
    title_style = if is_active, do: Style.new(fg: :yellow, attrs: [:bold]), else: Style.new(fg: :white)

    items = format_bead_items(state)

    stack(:vertical, [
      text("[Beads]", title_style),
      render_bordered_list(items, border_style, is_active)
    ])
  end

  defp render_detail_panel(state) do
    is_active = state.active_panel == :detail
    border_style = if is_active, do: Style.new(fg: :magenta), else: Style.new(fg: :white)
    title_style = if is_active, do: Style.new(fg: :magenta, attrs: [:bold]), else: Style.new(fg: :white)

    content = build_detail_content(state)

    stack(:vertical, [
      text("[Detail]", title_style),
      render_bordered_content(content, border_style)
    ])
  end

  defp render_bordered_list(items, style, is_active) do
    border_char = if is_active, do: "=", else: "-"
    width = 25

    top = "+" <> String.duplicate(border_char, width) <> "+"
    bottom = "+" <> String.duplicate(border_char, width) <> "+"

    item_lines =
      items
      |> Enum.map(fn item ->
        padded = String.pad_trailing(item, width)
        text("|" <> padded <> "|", style)
      end)

    stack(:vertical, [
      text(top, style)
      | item_lines ++ [text(bottom, style)]
    ])
  end

  defp render_bordered_content(content, style) do
    width = 40
    lines = String.split(content, "\n")

    top = "+" <> String.duplicate("-", width) <> "+"
    bottom = "+" <> String.duplicate("-", width) <> "+"

    content_lines =
      lines
      |> Enum.map(fn line ->
        truncated = String.slice(line, 0, width)
        padded = String.pad_trailing(truncated, width)
        text("|" <> padded <> "|", style)
      end)

    stack(:vertical, [
      text(top, style)
      | content_lines ++ [text(bottom, style)]
    ])
  end

  defp format_agent_items(state) do
    if state.agents == [] do
      ["  (no agents)"]
    else
      state.agents
      |> Enum.with_index()
      |> Enum.map(fn {agent, idx} ->
        prefix = if idx == state.selected_agent, do: "> ", else: "  "
        "#{prefix}#{agent[:name] || "Agent #{idx}"}"
      end)
    end
  end

  defp format_bead_items(state) do
    if state.beads == [] do
      ["  (no beads)"]
    else
      state.beads
      |> Enum.with_index()
      |> Enum.map(fn {bead, idx} ->
        prefix = if idx == state.selected_bead, do: "> ", else: "  "
        status = bead[:status] || "pending"
        "#{prefix}#{bead[:name] || "Bead #{idx}"} [#{status}]"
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
