defmodule OrchestratorTui.Screens.ProjectSelectorTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.Screens.ProjectSelector

  describe "init/1" do
    test "initializes with recent projects" do
      recent = [
        %{path: "/project/a", last_opened: "2026-01-13T10:00:00Z"},
        %{path: "/project/b", last_opened: "2026-01-12T10:00:00Z"}
      ]

      state = ProjectSelector.init(recent: recent)

      assert state.recent == recent
      assert state.selected == 0
      assert state.input_mode == false
      assert state.input_buffer == ""
    end
  end

  describe "update/2" do
    test "navigates down" do
      state = ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}])
      {new_state, _} = ProjectSelector.update(:navigate_down, state)
      assert new_state.selected == 1
    end

    test "navigates up" do
      state = %{ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}]) | selected: 1}
      {new_state, _} = ProjectSelector.update(:navigate_up, state)
      assert new_state.selected == 0
    end

    test "select returns project_selected effect" do
      state = ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}])
      {_state, effects} = ProjectSelector.update(:select, state)
      assert {:project_selected, "/a"} in effects
    end

    test "entering input mode" do
      state = ProjectSelector.init(recent: [])
      {new_state, _} = ProjectSelector.update(:new_path, state)
      assert new_state.input_mode == true
    end
  end
end
