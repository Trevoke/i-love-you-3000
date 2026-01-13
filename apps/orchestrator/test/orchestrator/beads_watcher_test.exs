defmodule Orchestrator.BeadsWatcherTest do
  use ExUnit.Case, async: false

  alias Orchestrator.BeadsWatcher

  @test_dir "/tmp/beads_watcher_test_#{:erlang.unique_integer([:positive])}"

  setup do
    File.rm_rf!(@test_dir)
    File.mkdir_p!(Path.join(@test_dir, ".beads"))
    on_exit(fn -> File.rm_rf!(@test_dir) end)
    {:ok, beads_dir: Path.join(@test_dir, ".beads")}
  end

  describe "start_link/1" do
    test "starts the watcher for a project", %{beads_dir: beads_dir} do
      assert {:ok, pid} =
               BeadsWatcher.start_link(
                 project_id: "test-project",
                 beads_dir: beads_dir,
                 name: :test_watcher
               )

      assert Process.alive?(pid)
      GenServer.stop(pid)
    end
  end

  describe "get_beads/1" do
    test "returns empty list when no beads file exists", %{beads_dir: beads_dir} do
      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_empty
        )

      assert [] = BeadsWatcher.get_beads(pid)
      GenServer.stop(pid)
    end

    test "parses beads from JSONL file", %{beads_dir: beads_dir} do
      # Write test beads file
      beads_file = Path.join(beads_dir, "issues.jsonl")

      content = """
      {"id":"bd-001","title":"First task","status":"pending","blocked_by":[]}
      {"id":"bd-002","title":"Second task","status":"in_progress","blocked_by":["bd-001"]}
      """

      File.write!(beads_file, content)

      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_parse
        )

      beads = BeadsWatcher.get_beads(pid)
      assert length(beads) == 2
      assert Enum.find(beads, &(&1.id == "bd-001"))
      assert Enum.find(beads, &(&1.id == "bd-002"))
      GenServer.stop(pid)
    end
  end

  describe "get_ready_beads/1" do
    test "returns only ready beads", %{beads_dir: beads_dir} do
      beads_file = Path.join(beads_dir, "issues.jsonl")

      content = """
      {"id":"bd-001","title":"Ready task","status":"pending","blocked_by":[]}
      {"id":"bd-002","title":"Blocked task","status":"pending","blocked_by":["bd-001"]}
      {"id":"bd-003","title":"In progress","status":"in_progress","blocked_by":[]}
      """

      File.write!(beads_file, content)

      {:ok, pid} =
        BeadsWatcher.start_link(
          project_id: "test-project",
          beads_dir: beads_dir,
          name: :test_watcher_ready
        )

      ready = BeadsWatcher.get_ready_beads(pid)
      assert length(ready) == 1
      assert hd(ready).id == "bd-001"
      GenServer.stop(pid)
    end
  end
end
