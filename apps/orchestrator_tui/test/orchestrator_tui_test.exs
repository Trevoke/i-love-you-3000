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
end
