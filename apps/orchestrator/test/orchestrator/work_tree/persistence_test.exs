defmodule Orchestrator.WorkTree.PersistenceTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{WorkUnit, WorkTree}

  setup do
    dir = Path.join(System.tmp_dir!(), "work_tree_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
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

    test "round-trips all known work unit types", %{project_path: path} do
      types = [:research, :implement, :test, :review, :merge, :assess, :complete, :image_rebuild]

      units =
        Map.new(types, fn type ->
          id = Atom.to_string(type)
          {id, WorkUnit.new(%{id: id, title: id, type: type, data: %{}})}
        end)

      :ok = WorkTree.Persistence.save(path, "run-types", units)
      {:ok, loaded} = WorkTree.Persistence.load(path, "run-types")

      for type <- types do
        id = Atom.to_string(type)
        assert loaded[id].type == type, "Expected type #{type} but got #{loaded[id].type}"
      end
    end

    test "round-trips a fan-out tree with parent/child relationships", %{project_path: path} do
      units = %{
        "write-plan" => WorkUnit.new(%{
          id: "write-plan", title: "Write Plan", type: :implement, data: %{}, blocked_by: []
        }),
        "create-beads" => WorkUnit.new(%{
          id: "create-beads", title: "Create Beads", type: :implement,
          data: %{}, blocked_by: ["write-plan"]
        }),
        "worker" => %WorkUnit{
          id: "worker", title: "Worker", type: :implement, data: %{},
          parent: nil, blocked_by: ["create-beads"], status: :completed,
          completed_at: DateTime.utc_now()
        },
        "bead-1-worker" => %WorkUnit{
          id: "bead-1-worker", title: "Auth Worker", type: :implement,
          parent: "worker", blocked_by: ["create-beads"],
          data: %{"bead_id" => "bead-1", "bead_title" => "Auth"},
          status: :completed, completed_at: DateTime.utc_now()
        },
        "bead-1-review" => %WorkUnit{
          id: "bead-1-review", title: "Auth Review", type: :review,
          parent: "worker", blocked_by: ["bead-1-worker"],
          data: %{"bead_id" => "bead-1"}, status: :running,
          assigned_to: "agent-1", started_at: DateTime.utc_now()
        },
        "bead-2-worker" => %WorkUnit{
          id: "bead-2-worker", title: "API Worker", type: :implement,
          parent: "worker", blocked_by: ["create-beads"],
          data: %{"bead_id" => "bead-2"}, status: :failed,
          error: "Agent crashed"
        },
        "finish" => WorkUnit.new(%{
          id: "finish", title: "Finish", type: :complete,
          data: %{}, blocked_by: ["worker"]
        })
      }

      :ok = WorkTree.Persistence.save(path, "run-fanout", units)
      {:ok, loaded} = WorkTree.Persistence.load(path, "run-fanout")

      assert map_size(loaded) == 7

      # Parent/child relationships preserved
      assert loaded["bead-1-worker"].parent == "worker"
      assert loaded["bead-1-review"].parent == "worker"
      assert loaded["bead-2-worker"].parent == "worker"
      assert loaded["finish"].parent == nil

      # Blocked-by preserved
      assert loaded["bead-1-review"].blocked_by == ["bead-1-worker"]
      assert loaded["finish"].blocked_by == ["worker"]

      # Status preserved
      assert loaded["bead-1-worker"].status == :completed
      assert loaded["bead-1-review"].status == :running
      assert loaded["bead-2-worker"].status == :failed

      # Types preserved
      assert loaded["bead-1-review"].type == :review
      assert loaded["finish"].type == :complete

      # Error preserved
      assert loaded["bead-2-worker"].error == "Agent crashed"

      # Data preserved
      assert loaded["bead-1-worker"].data["bead_id"] == "bead-1"
      assert loaded["bead-1-worker"].data["bead_title"] == "Auth"
    end
  end

  describe "update_metadata/3" do
    test "merges new keys into existing metadata", %{project_path: path} do
      run_id = "run-update-meta"

      # Write initial metadata
      :ok =
        WorkTree.Persistence.save_metadata(path, run_id, %{
          "template_source" => "docs/plans/test.md",
          "started_at" => "2026-01-01T00:00:00Z"
        })

      # Update with new key
      :ok =
        WorkTree.Persistence.update_metadata(path, run_id, %{
          "total_cost_usd" => 3.14
        })

      # Read back and verify both old and new keys present
      meta_path = Path.join([path, ".ilyk3k", "runs", run_id, "metadata.json"])
      {:ok, data} = File.read(meta_path) |> elem(1) |> Jason.decode()

      assert data["template_source"] == "docs/plans/test.md"
      assert data["started_at"] == "2026-01-01T00:00:00Z"
      assert data["total_cost_usd"] == 3.14
    end

    test "overwrites existing keys", %{project_path: path} do
      run_id = "run-update-overwrite"

      :ok =
        WorkTree.Persistence.save_metadata(path, run_id, %{
          "total_cost_usd" => 1.0
        })

      :ok =
        WorkTree.Persistence.update_metadata(path, run_id, %{
          "total_cost_usd" => 5.0
        })

      meta_path = Path.join([path, ".ilyk3k", "runs", run_id, "metadata.json"])
      {:ok, data} = File.read(meta_path) |> elem(1) |> Jason.decode()

      assert data["total_cost_usd"] == 5.0
    end

    test "creates metadata file if it does not exist", %{project_path: path} do
      run_id = "run-update-new"
      run_dir = Path.join([path, ".ilyk3k", "runs", run_id])
      File.mkdir_p!(run_dir)

      :ok =
        WorkTree.Persistence.update_metadata(path, run_id, %{
          "total_cost_usd" => 2.5
        })

      meta_path = Path.join(run_dir, "metadata.json")
      {:ok, data} = File.read(meta_path) |> elem(1) |> Jason.decode()

      assert data["total_cost_usd"] == 2.5
    end
  end

  describe "list_runs/1" do
    test "loads runs with fan-out tree data", %{project_path: path} do
      run_id = "run-fanout-list"

      units = %{
        "step-1" => WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{}}),
        "parent" => %WorkUnit{
          id: "parent", title: "Parent", type: :implement, data: %{},
          status: :pending, blocked_by: ["step-1"]
        },
        "child-1" => %WorkUnit{
          id: "child-1", title: "Child", type: :review,
          parent: "parent", data: %{}, status: :completed,
          completed_at: DateTime.utc_now()
        },
        "child-2" => %WorkUnit{
          id: "child-2", title: "Child 2", type: :assess,
          parent: "parent", data: %{}, status: :failed,
          error: "bad"
        }
      }

      :ok = WorkTree.Persistence.save(path, run_id, units)
      :ok = WorkTree.Persistence.save_metadata(path, run_id, %{
        "template_source" => "docs/plans/test.md",
        "started_at" => DateTime.to_iso8601(DateTime.utc_now())
      })

      runs = WorkTree.Persistence.list_runs(path)
      assert length(runs) == 1

      run = hd(runs)
      assert run.id == run_id
      assert run.stats.total == 4
    end
  end
end
