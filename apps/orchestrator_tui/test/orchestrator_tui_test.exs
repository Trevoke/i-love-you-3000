defmodule OrchestratorTuiTest do
  use ExUnit.Case

  alias OrchestratorTui.App

  describe "App.init/1" do
    test "initializes with default state" do
      state = App.init([])

      assert state.active_panel == :agents
      assert state.agents == []
      assert state.beads == []
      assert state.input_mode == false
    end
  end

  describe "App.update/2" do
    test "cycles panels on :cycle_panel message" do
      state = App.init([])
      assert state.active_panel == :agents

      {state, _effects} = App.update(:cycle_panel, state)
      assert state.active_panel == :beads

      {state, _effects} = App.update(:cycle_panel, state)
      assert state.active_panel == :detail

      {state, _effects} = App.update(:cycle_panel, state)
      assert state.active_panel == :agents
    end

    test "quit message returns quit effect" do
      state = App.init([])
      {_state, effects} = App.update(:quit, state)
      assert :quit in effects
    end
  end

  describe "update/2 agent events" do
    test "agent_spawned adds agent to list" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [],
        selected_agent: nil,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      payload = %{"agent_id" => "agent-123", "type" => "lead"}
      {new_state, _effects} = OrchestratorTui.App.update({:agent_spawned, payload}, state)

      assert length(new_state.agents) == 1
      assert hd(new_state.agents).id == "agent-123"
      assert new_state.selected_agent == 0
    end

    test "agent_spawned preserves existing agents" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [%{id: "existing", type: "worker", status: "running", name: "worker existing"}],
        selected_agent: 0,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      payload = %{"agent_id" => "new-agent", "type" => "lead"}
      {new_state, _effects} = OrchestratorTui.App.update({:agent_spawned, payload}, state)

      assert length(new_state.agents) == 2
      assert Enum.map(new_state.agents, & &1.id) == ["existing", "new-agent"]
    end

    test "agent_stopped removes agent from list" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [
          %{id: "agent-1", type: "lead", status: "running", name: "lead agent-1"},
          %{id: "agent-2", type: "worker", status: "running", name: "worker agent-2"}
        ],
        selected_agent: 1,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      payload = %{"agent_id" => "agent-1"}
      {new_state, _effects} = OrchestratorTui.App.update({:agent_stopped, payload}, state)

      assert length(new_state.agents) == 1
      assert hd(new_state.agents).id == "agent-2"
      # Adjusted since removed agent was before selection
      assert new_state.selected_agent == 0
    end

    test "agent_stopped handles empty result" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [%{id: "only-agent", type: "lead", status: "running", name: "lead only-agent"}],
        selected_agent: 0,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      payload = %{"agent_id" => "only-agent"}
      {new_state, _effects} = OrchestratorTui.App.update({:agent_stopped, payload}, state)

      assert new_state.agents == []
      assert new_state.selected_agent == nil
    end
  end

  describe "update/2 stop_selected" do
    test "stop_selected with valid selection doesn't crash" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [%{id: "agent-1", type: "lead", status: "running", name: "lead agent-1"}],
        selected_agent: 0,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      # This just verifies it doesn't crash - the actual side effect is Connection.stop_agent
      {new_state, _effects} = OrchestratorTui.App.update(:stop_selected, state)
      assert new_state == state
    end

    test "stop_selected with no selection is no-op" do
      state = %OrchestratorTui.App{
        screen: :dashboard,
        agents: [],
        selected_agent: nil,
        project_path: nil,
        connection_status: :disconnected,
        selector_state: nil,
        active_panel: :agents,
        beads: [],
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

      {new_state, _effects} = OrchestratorTui.App.update(:stop_selected, state)
      assert new_state == state
    end
  end
end
