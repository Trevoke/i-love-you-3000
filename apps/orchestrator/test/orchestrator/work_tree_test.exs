defmodule Orchestrator.WorkTreeTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{WorkUnit, WorkTree}

  defp make_unit(id, opts \\ []) do
    %WorkUnit{
      id: id,
      title: opts[:title] || id,
      type: opts[:type] || :implement,
      parent: opts[:parent],
      blocked_by: opts[:blocked_by] || [],
      data: opts[:data] || %{},
      status: opts[:status] || :pending,
      output: opts[:output]
    }
  end

  defp units_map(units), do: Map.new(units, &{&1.id, &1})

  describe "ready_units/1" do
    test "returns units that are pending with all deps completed" do
      units = units_map([
        make_unit("a", status: :completed),
        make_unit("b", blocked_by: ["a"]),
        make_unit("c", blocked_by: ["a"]),
        make_unit("d", blocked_by: ["b", "c"])
      ])

      ready = WorkTree.ready_units(units)
      ids = Enum.map(ready, & &1.id) |> Enum.sort()

      assert ids == ["b", "c"]
    end

    test "returns root units with no deps" do
      units = units_map([
        make_unit("a"),
        make_unit("b")
      ])

      ready = WorkTree.ready_units(units)
      assert length(ready) == 2
    end

    test "skips parent-only grouping units" do
      units = units_map([
        make_unit("root"),
        make_unit("child-a", parent: "root"),
        make_unit("child-b", parent: "root")
      ])

      ready = WorkTree.ready_units(units)
      ids = Enum.map(ready, & &1.id) |> Enum.sort()

      # root has children so it's a grouping - skip it
      assert ids == ["child-a", "child-b"]
    end
  end

  describe "completed_parents/1" do
    test "returns parent IDs whose children are all terminal" do
      units = units_map([
        make_unit("root"),
        make_unit("a", parent: "root", status: :completed),
        make_unit("b", parent: "root", status: :completed)
      ])

      assert WorkTree.completed_parents(units) == ["root"]
    end

    test "does not return parent with running children" do
      units = units_map([
        make_unit("root"),
        make_unit("a", parent: "root", status: :completed),
        make_unit("b", parent: "root", status: :running)
      ])

      assert WorkTree.completed_parents(units) == []
    end
  end

  describe "root_complete?/1" do
    test "true when all units are terminal" do
      units = units_map([
        make_unit("a", status: :completed),
        make_unit("b", status: :completed)
      ])

      assert WorkTree.root_complete?(units)
    end

    test "false when any unit is still running" do
      units = units_map([
        make_unit("a", status: :completed),
        make_unit("b", status: :running)
      ])

      refute WorkTree.root_complete?(units)
    end
  end

  describe "leaf_outputs/1" do
    test "returns outputs from units that have no children" do
      units = units_map([
        make_unit("root"),
        make_unit("a", parent: "root", status: :completed, output: %{x: 1}),
        make_unit("b", parent: "root", status: :completed, output: %{x: 2})
      ])

      outputs = WorkTree.leaf_outputs(units)

      assert map_size(outputs) == 2
      assert outputs["a"].x == 1
      assert outputs["b"].x == 2
    end
  end

  describe "stats/1" do
    test "returns counts by status" do
      units = units_map([
        make_unit("a", status: :completed),
        make_unit("b", status: :running),
        make_unit("c", status: :pending),
        make_unit("d", status: :failed)
      ])

      stats = WorkTree.stats(units)

      assert stats.total == 4
      assert stats.completed == 1
      assert stats.running == 1
      assert stats.pending == 1
      assert stats.failed == 1
    end
  end

  describe "ready_units/2 with concurrency limits" do
    test "caps children of a parent to max_concurrency" do
      units = units_map([
        make_unit("parent"),
        make_unit("child-1", parent: "parent", blocked_by: ["source"]),
        make_unit("child-2", parent: "parent", blocked_by: ["source"]),
        make_unit("child-3", parent: "parent", blocked_by: ["source"]),
        make_unit("child-4", parent: "parent", blocked_by: ["source"]),
        make_unit("source", status: :completed)
      ])

      concurrency_limits = %{"parent" => 2}

      ready = WorkTree.ready_units(units, concurrency_limits)
      assert length(ready) == 2
    end

    test "counts running children against concurrency limit" do
      units = units_map([
        make_unit("parent"),
        make_unit("child-1", parent: "parent", blocked_by: ["source"], status: :running),
        make_unit("child-2", parent: "parent", blocked_by: ["source"]),
        make_unit("child-3", parent: "parent", blocked_by: ["source"]),
        make_unit("source", status: :completed)
      ])

      concurrency_limits = %{"parent" => 2}

      ready = WorkTree.ready_units(units, concurrency_limits)
      # 1 running + 1 new = 2 max
      assert length(ready) == 1
    end

    test "no limit when parent not in concurrency_limits" do
      units = units_map([
        make_unit("parent"),
        make_unit("child-1", parent: "parent"),
        make_unit("child-2", parent: "parent"),
        make_unit("child-3", parent: "parent")
      ])

      ready = WorkTree.ready_units(units, %{})
      assert length(ready) == 3
    end
  end
end
