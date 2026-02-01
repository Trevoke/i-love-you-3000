defmodule OrchestratorTui.RecentProjectsTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.RecentProjects

  setup do
    path = Path.join(System.tmp_dir!(), "recent_projects_test_#{System.unique_integer([:positive])}.json")
    on_exit(fn -> File.rm(path) end)
    %{path: path}
  end

  describe "list/1" do
    test "returns empty list when file doesn't exist", %{path: path} do
      assert [] == RecentProjects.list(path)
    end

    test "returns recent projects sorted by last_opened", %{path: path} do
      RecentProjects.add("/project/a", path)
      RecentProjects.add("/project/b", path)

      [first, second] = RecentProjects.list(path)
      assert first.path == "/project/b"
      assert second.path == "/project/a"
    end
  end

  describe "add/2" do
    test "adds a new project", %{path: path} do
      assert :ok = RecentProjects.add("/my/project", path)
      assert [%{path: "/my/project"}] = RecentProjects.list(path)
    end

    test "moves existing project to top", %{path: path} do
      RecentProjects.add("/project/a", path)
      RecentProjects.add("/project/b", path)
      RecentProjects.add("/project/a", path)

      [first | _] = RecentProjects.list(path)
      assert first.path == "/project/a"
    end

    test "limits to max_recent entries", %{path: path} do
      for i <- 1..15 do
        RecentProjects.add("/project/#{i}", path)
      end

      projects = RecentProjects.list(path)
      assert length(projects) == 10
    end
  end
end
