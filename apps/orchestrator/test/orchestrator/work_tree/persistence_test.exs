defmodule Orchestrator.WorkTree.PersistenceTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{WorkUnit, WorkTree}

  setup do
    dir = Path.join(System.tmp_dir!(), "work_tree_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{project_path: dir}
  end

  describe "save/3 and load/2" do
    test "round-trips a work tree", %{project_path: path} do
      run_id = "run-test-001"

      units = %{
        "root" => WorkUnit.new(%{id: "root", title: "Root", type: :implement, data: %{}}),
        "child" => WorkUnit.new(%{id: "child", title: "Child", type: :test, parent: "root", blocked_by: [], data: %{}})
      }

      :ok = WorkTree.Persistence.save(path, run_id, units)
      {:ok, loaded} = WorkTree.Persistence.load(path, run_id)

      assert map_size(loaded) == 2
      assert loaded["root"].id == "root"
      assert loaded["child"].parent == "root"
    end

    test "returns error for missing run", %{project_path: path} do
      assert {:error, :not_found} = WorkTree.Persistence.load(path, "nonexistent")
    end
  end
end
