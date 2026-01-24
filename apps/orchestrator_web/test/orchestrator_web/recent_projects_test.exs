defmodule OrchestratorWeb.RecentProjectsTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.RecentProjects

  @test_config_dir System.tmp_dir!() |> Path.join("orchestrator_test_#{:rand.uniform(100_000)}")

  setup do
    File.mkdir_p!(@test_config_dir)
    on_exit(fn -> File.rm_rf!(@test_config_dir) end)
    Application.put_env(:orchestrator_web, :config_dir, @test_config_dir)
    :ok
  end

  describe "list/0" do
    test "returns empty list when no recent file exists" do
      assert RecentProjects.list() == []
    end

    test "returns projects from recent file" do
      recent_file = Path.join(@test_config_dir, "recent.json")
      projects = [%{"path" => "/home/user/project1", "timestamp" => "2026-01-15T10:00:00Z"}]
      File.write!(recent_file, Jason.encode!(projects))

      result = RecentProjects.list()
      assert length(result) == 1
      assert hd(result).path == "/home/user/project1"
    end
  end

  describe "add/1" do
    test "adds project to recent list" do
      RecentProjects.add("/home/user/new-project")

      result = RecentProjects.list()
      assert length(result) == 1
      assert hd(result).path == "/home/user/new-project"
    end

    test "moves existing project to top" do
      RecentProjects.add("/home/user/project1")
      RecentProjects.add("/home/user/project2")
      RecentProjects.add("/home/user/project1")

      result = RecentProjects.list()
      assert length(result) == 2
      assert hd(result).path == "/home/user/project1"
    end
  end

  describe "remove/1" do
    test "removes specified paths from recent list" do
      RecentProjects.add("/home/user/project1")
      RecentProjects.add("/home/user/project2")
      RecentProjects.add("/home/user/project3")

      RecentProjects.remove(["/home/user/project1", "/home/user/project3"])

      result = RecentProjects.list()
      assert length(result) == 1
      assert hd(result).path == "/home/user/project2"
    end

    test "handles removing non-existent paths gracefully" do
      RecentProjects.add("/home/user/project1")

      RecentProjects.remove(["/home/user/nonexistent"])

      result = RecentProjects.list()
      assert length(result) == 1
    end

    test "handles empty list" do
      RecentProjects.add("/home/user/project1")

      RecentProjects.remove([])

      result = RecentProjects.list()
      assert length(result) == 1
    end
  end
end
