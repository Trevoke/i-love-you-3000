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

  describe "input mode" do
    test "input_char appends character" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true}
      {new_state, _} = ProjectSelector.update({:input_char, "a"}, state)
      assert new_state.input_buffer == "a"
    end

    test "backspace removes last character" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true, input_buffer: "abc"}
      {new_state, _} = ProjectSelector.update(:backspace, state)
      assert new_state.input_buffer == "ab"
    end

    test "backspace on empty buffer returns empty" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true, input_buffer: ""}
      {new_state, _} = ProjectSelector.update(:backspace, state)
      assert new_state.input_buffer == ""
    end

    test "submit_path returns project_selected effect" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true, input_buffer: "/my/path"}
      {new_state, effects} = ProjectSelector.update(:submit_path, state)
      assert {:project_selected, "/my/path"} in effects
      assert new_state.input_mode == false
    end

    test "submit_path with empty buffer does nothing" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true, input_buffer: ""}
      {new_state, effects} = ProjectSelector.update(:submit_path, state)
      assert effects == []
      assert new_state.input_mode == true
    end

    test "cancel_input exits input mode" do
      state = %{ProjectSelector.init(recent: []) | input_mode: true, input_buffer: "test"}
      {new_state, _} = ProjectSelector.update(:cancel_input, state)
      assert new_state.input_mode == false
      assert new_state.input_buffer == ""
    end
  end

  describe "navigation boundaries" do
    test "navigate_down at last item stays at last" do
      state = %{ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}]) | selected: 1}
      {new_state, _} = ProjectSelector.update(:navigate_down, state)
      assert new_state.selected == 1
    end

    test "navigate_up at first item stays at first" do
      state = ProjectSelector.init(recent: [%{path: "/a"}, %{path: "/b"}])
      {new_state, _} = ProjectSelector.update(:navigate_up, state)
      assert new_state.selected == 0
    end

    test "select from empty list returns no effect" do
      state = ProjectSelector.init(recent: [])
      {_state, effects} = ProjectSelector.update(:select, state)
      assert effects == []
    end
  end
end
