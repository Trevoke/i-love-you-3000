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

  describe "tab completion" do
    setup do
      # Create temp directories for testing
      test_dir = "/tmp/project_selector_test_#{System.unique_integer([:positive])}"
      File.mkdir_p!(Path.join(test_dir, "projects"))
      File.mkdir_p!(Path.join(test_dir, "programs"))
      File.mkdir_p!(Path.join(test_dir, "other"))
      # Create a file to ensure we only complete directories
      File.write!(Path.join(test_dir, "profile.txt"), "test")

      on_exit(fn -> File.rm_rf!(test_dir) end)
      %{test_dir: test_dir}
    end

    test "tab_complete with single match completes fully", %{test_dir: test_dir} do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "#{test_dir}/o"
      }

      {new_state, _} = ProjectSelector.update(:tab_complete, state)
      assert new_state.input_buffer == "#{test_dir}/other/"
      assert new_state.completions == []
    end

    test "tab_complete with multiple matches shows candidates", %{test_dir: test_dir} do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "#{test_dir}/pro"
      }

      {new_state, _} = ProjectSelector.update(:tab_complete, state)
      assert new_state.input_buffer == "#{test_dir}/pro"
      assert "programs" in new_state.completions
      assert "projects" in new_state.completions
      assert length(new_state.completions) == 2
    end

    test "tab_complete cycles through completions", %{test_dir: test_dir} do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "#{test_dir}/pro",
          completions: ["programs", "projects"],
          completion_index: nil,
          completion_base: test_dir
      }

      {new_state, _} = ProjectSelector.update(:tab_complete, state)
      assert new_state.completion_index == 0
      assert String.ends_with?(new_state.input_buffer, "programs/")

      {new_state2, _} = ProjectSelector.update(:tab_complete, new_state)
      assert new_state2.completion_index == 1
      assert String.ends_with?(new_state2.input_buffer, "projects/")
    end

    test "input_char clears completions", %{test_dir: test_dir} do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "#{test_dir}/pro",
          completions: ["programs", "projects"],
          completion_index: 0,
          completion_base: test_dir
      }

      {new_state, _} = ProjectSelector.update({:input_char, "g"}, state)
      assert new_state.completions == []
      assert new_state.completion_index == nil
      assert new_state.completion_base == nil
    end

    test "tab_complete with no matches does nothing" do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "/nonexistent/path/xyz"
      }

      {new_state, _} = ProjectSelector.update(:tab_complete, state)
      assert new_state.input_buffer == "/nonexistent/path/xyz"
      assert new_state.completions == []
    end

    test "tab_complete only shows directories not files", %{test_dir: test_dir} do
      state = %{
        ProjectSelector.init(recent: [])
        | input_mode: true,
          input_buffer: "#{test_dir}/pro"
      }

      {new_state, _} = ProjectSelector.update(:tab_complete, state)
      # profile.txt starts with "pro" but should not be in completions
      refute "profile.txt" in new_state.completions
    end
  end
end
