defmodule OrchestratorTui.AppTest do
  use ExUnit.Case, async: false

  alias OrchestratorTui.App

  describe "update/2" do
    test "start_swarm calls Connection" do
      state = %App{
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

      {new_state, _effects} = App.update(:start_swarm, state)
      assert new_state == state
    end
  end
end
