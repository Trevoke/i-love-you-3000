# Unified Work Execution Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Replace three parallel tracking systems (graph-based, parallel groups, bead fan-out) with a single work unit model using `parent` groupings and `blocked_by` dependencies.

**Architecture:** WorkUnit is the single runtime abstraction. Beads (`.beads/issues.jsonl`) are the persistence layer. The executor runs a simple greedy loop: find ready units, spawn agents, repeat until done. Parent completion bubbles up via tree structure, not via a separate graph.

**Tech Stack:** Elixir, GenServer, Phoenix PubSub, Phoenix LiveView

**Design Doc:** `docs/plans/2026-01-29-unified-work-execution-design.md`

---

## Task 1: Rewrite WorkUnit struct

Replace the assembly-line WorkUnit (which has `current_node`) with the unified model (which has `parent`, `blocked_by`, `type`).

**Files:**
- Rewrite: `apps/orchestrator/lib/orchestrator/work_unit.ex`
- Rewrite: `apps/orchestrator/test/orchestrator/work_unit_test.exs`

**Step 1: Write the failing tests**

Replace the entire test file. These tests define the new WorkUnit contract:

```elixir
defmodule Orchestrator.WorkUnitTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkUnit

  describe "new/1" do
    test "creates work unit from required fields" do
      unit = WorkUnit.new(%{
        id: "impl-auth",
        title: "Implement auth",
        type: :implement,
        data: %{prompt: "Build login"}
      })

      assert unit.id == "impl-auth"
      assert unit.title == "Implement auth"
      assert unit.type == :implement
      assert unit.status == :pending
      assert unit.parent == nil
      assert unit.blocked_by == []
      assert unit.data == %{prompt: "Build login"}
      assert unit.assigned_to == nil
      assert unit.output == nil
      assert unit.error == nil
    end

    test "creates work unit with parent and blocked_by" do
      unit = WorkUnit.new(%{
        id: "test-auth",
        title: "Test auth",
        type: :test,
        parent: "root",
        blocked_by: ["impl-auth"],
        data: %{}
      })

      assert unit.parent == "root"
      assert unit.blocked_by == ["impl-auth"]
    end
  end

  describe "ready?/2" do
    test "ready when pending and all blocked_by units are completed" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, blocked_by: ["u0"], data: %{}})
      units = %{"u0" => %WorkUnit{id: "u0", status: :completed}}

      assert WorkUnit.ready?(unit, units)
    end

    test "not ready when blocked_by unit is still pending" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, blocked_by: ["u0"], data: %{}})
      units = %{"u0" => %WorkUnit{id: "u0", status: :pending}}

      refute WorkUnit.ready?(unit, units)
    end

    test "not ready when status is not pending" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, blocked_by: [], data: %{}}
      refute WorkUnit.ready?(unit, %{})
    end

    test "ready when no blocked_by and pending" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, data: %{}})
      assert WorkUnit.ready?(unit, %{})
    end
  end

  describe "start/2" do
    test "transitions from pending to running with container" do
      unit = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, data: %{}})
      started = WorkUnit.start(unit, "container-abc")

      assert started.status == :running
      assert started.assigned_to == "container-abc"
      assert started.started_at != nil
    end

    test "raises if not pending" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}

      assert_raise ArgumentError, fn ->
        WorkUnit.start(unit, "container-abc")
      end
    end
  end

  describe "complete/2" do
    test "marks running unit as completed with output" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}
      completed = WorkUnit.complete(unit, %{result: "done"})

      assert completed.status == :completed
      assert completed.output == %{result: "done"}
      assert completed.completed_at != nil
    end
  end

  describe "fail/2" do
    test "marks running unit as failed with error" do
      unit = %WorkUnit{id: "u1", status: :running, type: :implement, data: %{}}
      failed = WorkUnit.fail(unit, "Agent crashed")

      assert failed.status == :failed
      assert failed.error == "Agent crashed"
    end
  end

  describe "reset_for_retry/1" do
    test "resets failed unit to pending" do
      unit = %WorkUnit{id: "u1", status: :failed, type: :implement, data: %{}, error: "crash"}
      reset = WorkUnit.reset_for_retry(unit)

      assert reset.status == :pending
      assert reset.error == nil
      assert reset.assigned_to == nil
    end
  end

  describe "parent_complete?/2" do
    test "parent is complete when all children have terminal status" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}},
        "child-1" => %WorkUnit{id: "child-1", status: :completed, type: :implement, parent: "root", data: %{}},
        "child-2" => %WorkUnit{id: "child-2", status: :completed, type: :implement, parent: "root", data: %{}}
      }

      assert WorkUnit.parent_complete?("root", units)
    end

    test "parent is not complete when a child is still running" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}},
        "child-1" => %WorkUnit{id: "child-1", status: :completed, type: :implement, parent: "root", data: %{}},
        "child-2" => %WorkUnit{id: "child-2", status: :running, type: :implement, parent: "root", data: %{}}
      }

      refute WorkUnit.parent_complete?("root", units)
    end

    test "parent with no children is not complete" do
      units = %{
        "root" => %WorkUnit{id: "root", status: :pending, type: :implement, parent: nil, data: %{}}
      }

      refute WorkUnit.parent_complete?("root", units)
    end
  end

  describe "children/2" do
    test "returns all direct children of a parent" do
      units = %{
        "root" => %WorkUnit{id: "root", parent: nil, status: :pending, type: :implement, data: %{}},
        "a" => %WorkUnit{id: "a", parent: "root", status: :pending, type: :implement, data: %{}},
        "b" => %WorkUnit{id: "b", parent: "root", status: :pending, type: :implement, data: %{}},
        "c" => %WorkUnit{id: "c", parent: "a", status: :pending, type: :implement, data: %{}}
      }

      children = WorkUnit.children("root", units)
      ids = Enum.map(children, & &1.id) |> Enum.sort()

      assert ids == ["a", "b"]
    end
  end

  describe "serialization" do
    test "to_map/1 and from_map/1 round-trip" do
      unit = WorkUnit.new(%{
        id: "u1",
        title: "Test",
        type: :implement,
        parent: "root",
        blocked_by: ["u0"],
        data: %{prompt: "hello"}
      })

      map = WorkUnit.to_map(unit)
      restored = WorkUnit.from_map(map)

      assert restored.id == unit.id
      assert restored.title == unit.title
      assert restored.type == unit.type
      assert restored.parent == unit.parent
      assert restored.blocked_by == unit.blocked_by
      assert restored.status == unit.status
    end
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_unit_test.exs -v`
Expected: Compilation errors (new/1 doesn't exist, missing fields)

**Step 3: Write the implementation**

Replace `apps/orchestrator/lib/orchestrator/work_unit.ex`:

```elixir
defmodule Orchestrator.WorkUnit do
  @moduledoc """
  Represents a unit of work in the execution pipeline.

  Work units form a tree via `parent` and a DAG via `blocked_by`.
  A parent is a grouping only (never executed). A unit is ready when
  it is pending and all its `blocked_by` units are completed.
  """

  @type status :: :pending | :running | :completed | :failed
  @type work_type :: :research | :implement | :test | :review | :merge | :assess | :complete | atom()

  @type t :: %__MODULE__{
    id: String.t(),
    title: String.t() | nil,
    type: work_type(),
    parent: String.t() | nil,
    blocked_by: [String.t()],
    data: map(),
    status: status(),
    assigned_to: String.t() | nil,
    output: map() | nil,
    error: String.t() | nil,
    started_at: DateTime.t() | nil,
    completed_at: DateTime.t() | nil
  }

  @enforce_keys [:id, :type, :data]
  defstruct [
    :id,
    :title,
    :type,
    :parent,
    :assigned_to,
    :output,
    :error,
    :started_at,
    :completed_at,
    blocked_by: [],
    data: %{},
    status: :pending
  ]

  @doc "Creates a new work unit from a map of attributes."
  @spec new(map()) :: t()
  def new(attrs) do
    %__MODULE__{
      id: Map.fetch!(attrs, :id),
      title: Map.get(attrs, :title),
      type: Map.fetch!(attrs, :type),
      parent: Map.get(attrs, :parent),
      blocked_by: Map.get(attrs, :blocked_by, []),
      data: Map.get(attrs, :data, %{}),
      status: :pending
    }
  end

  @doc "Returns true if the unit is ready to execute."
  @spec ready?(t(), %{String.t() => t()}) :: boolean()
  def ready?(%__MODULE__{status: :pending, blocked_by: blocked_by}, all_units) do
    Enum.all?(blocked_by, fn dep_id ->
      case Map.get(all_units, dep_id) do
        %__MODULE__{status: :completed} -> true
        _ -> false
      end
    end)
  end

  def ready?(%__MODULE__{}, _all_units), do: false

  @doc "Starts the unit with a container."
  @spec start(t(), String.t()) :: t()
  def start(%__MODULE__{status: :pending} = unit, container_id) do
    %{unit | status: :running, assigned_to: container_id, started_at: DateTime.utc_now()}
  end

  def start(%__MODULE__{}, _container_id) do
    raise ArgumentError, "can only start a pending work unit"
  end

  @doc "Marks unit as completed with output."
  @spec complete(t(), map()) :: t()
  def complete(%__MODULE__{status: :running} = unit, output \\ %{}) do
    %{unit | status: :completed, output: output, completed_at: DateTime.utc_now()}
  end

  @doc "Marks unit as failed with error."
  @spec fail(t(), String.t()) :: t()
  def fail(%__MODULE__{status: :running} = unit, error) do
    %{unit | status: :failed, error: error}
  end

  @doc "Resets failed unit for retry."
  @spec reset_for_retry(t()) :: t()
  def reset_for_retry(%__MODULE__{status: :failed} = unit) do
    %{unit | status: :pending, error: nil, assigned_to: nil}
  end

  @doc "Returns true if all children of the given parent have terminal status."
  @spec parent_complete?(String.t(), %{String.t() => t()}) :: boolean()
  def parent_complete?(parent_id, all_units) do
    kids = children(parent_id, all_units)

    length(kids) > 0 and
      Enum.all?(kids, fn child -> child.status in [:completed, :failed] end)
  end

  @doc "Returns direct children of a parent."
  @spec children(String.t(), %{String.t() => t()}) :: [t()]
  def children(parent_id, all_units) do
    all_units
    |> Map.values()
    |> Enum.filter(fn unit -> unit.parent == parent_id end)
  end

  @doc "Serializes to map for persistence."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = unit) do
    %{
      "id" => unit.id,
      "title" => unit.title,
      "type" => Atom.to_string(unit.type),
      "parent" => unit.parent,
      "blocked_by" => unit.blocked_by,
      "data" => stringify_keys(unit.data),
      "status" => Atom.to_string(unit.status),
      "assigned_to" => unit.assigned_to,
      "output" => unit.output,
      "error" => unit.error,
      "started_at" => datetime_to_string(unit.started_at),
      "completed_at" => datetime_to_string(unit.completed_at)
    }
  end

  @doc "Deserializes from map."
  @spec from_map(map()) :: t()
  def from_map(map) do
    %__MODULE__{
      id: map["id"],
      title: map["title"],
      type: String.to_existing_atom(map["type"]),
      parent: map["parent"],
      blocked_by: map["blocked_by"] || [],
      data: map["data"] || %{},
      status: parse_status(map["status"]),
      assigned_to: map["assigned_to"],
      output: map["output"],
      error: map["error"],
      started_at: string_to_datetime(map["started_at"]),
      completed_at: string_to_datetime(map["completed_at"])
    }
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp parse_status("pending"), do: :pending
  defp parse_status("running"), do: :running
  defp parse_status("completed"), do: :completed
  defp parse_status("failed"), do: :failed

  defp datetime_to_string(nil), do: nil
  defp datetime_to_string(dt), do: DateTime.to_iso8601(dt)

  defp string_to_datetime(nil), do: nil
  defp string_to_datetime(s) do
    {:ok, dt, _offset} = DateTime.from_iso8601(s)
    dt
  end
end
```

**Step 4: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_unit_test.exs -v`
Expected: All pass

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_unit.ex apps/orchestrator/test/orchestrator/work_unit_test.exs
git commit -m "feat: rewrite WorkUnit with parent/blocked_by model"
```

---

## Task 2: Add WorkOutput struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/work_output.ex`
- Create: `apps/orchestrator/test/orchestrator/work_output_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule Orchestrator.WorkOutputTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkOutput

  describe "new/1" do
    test "creates work output with required fields" do
      output = WorkOutput.new(%{
        work_unit_id: "impl-auth",
        status: :success,
        result: %{files_changed: 3},
        container_id: "orchestrator-123"
      })

      assert output.work_unit_id == "impl-auth"
      assert output.status == :success
      assert output.result == %{files_changed: 3}
      assert output.container_id == "orchestrator-123"
    end
  end

  describe "serialization" do
    test "to_map/1 and from_map/1 round-trip" do
      output = WorkOutput.new(%{
        work_unit_id: "u1",
        status: :success,
        result: %{done: true},
        container_id: "c1"
      })

      map = WorkOutput.to_map(output)
      restored = WorkOutput.from_map(map)

      assert restored.work_unit_id == output.work_unit_id
      assert restored.status == output.status
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_output_test.exs -v`
Expected: Module not found

**Step 3: Write minimal implementation**

Create `apps/orchestrator/lib/orchestrator/work_output.ex`:

```elixir
defmodule Orchestrator.WorkOutput do
  @moduledoc """
  Output produced by a completed work unit.
  """

  @type t :: %__MODULE__{
    work_unit_id: String.t(),
    status: :success | :failure,
    result: map() | nil,
    error: String.t() | nil,
    started_at: DateTime.t() | nil,
    completed_at: DateTime.t() | nil,
    container_id: String.t() | nil
  }

  defstruct [
    :work_unit_id,
    :status,
    :result,
    :error,
    :started_at,
    :completed_at,
    :container_id
  ]

  @spec new(map()) :: t()
  def new(attrs) do
    %__MODULE__{
      work_unit_id: Map.fetch!(attrs, :work_unit_id),
      status: Map.fetch!(attrs, :status),
      result: Map.get(attrs, :result),
      error: Map.get(attrs, :error),
      started_at: Map.get(attrs, :started_at),
      completed_at: Map.get(attrs, :completed_at),
      container_id: Map.get(attrs, :container_id)
    }
  end

  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = o) do
    %{
      "work_unit_id" => o.work_unit_id,
      "status" => Atom.to_string(o.status),
      "result" => o.result,
      "error" => o.error,
      "started_at" => if(o.started_at, do: DateTime.to_iso8601(o.started_at)),
      "completed_at" => if(o.completed_at, do: DateTime.to_iso8601(o.completed_at)),
      "container_id" => o.container_id
    }
  end

  @spec from_map(map()) :: t()
  def from_map(map) do
    %__MODULE__{
      work_unit_id: map["work_unit_id"],
      status: String.to_existing_atom(map["status"]),
      result: map["result"],
      error: map["error"],
      started_at: parse_dt(map["started_at"]),
      completed_at: parse_dt(map["completed_at"]),
      container_id: map["container_id"]
    }
  end

  defp parse_dt(nil), do: nil
  defp parse_dt(s) do
    {:ok, dt, _} = DateTime.from_iso8601(s)
    dt
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_output_test.exs -v`
Expected: All pass

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_output.ex apps/orchestrator/test/orchestrator/work_output_test.exs
git commit -m "feat: add WorkOutput struct for unit completion data"
```

---

## Task 3: Add WorkTree module (tree operations)

The work unit tree needs a module for tree-level operations: finding ready units, checking parent completion, collecting subtree outputs.

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/work_tree.ex`
- Create: `apps/orchestrator/test/orchestrator/work_tree_test.exs`

**Step 1: Write the failing tests**

```elixir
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
end
```

**Step 2: Run tests to verify they fail**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree_test.exs -v`
Expected: Module not found

**Step 3: Write implementation**

Create `apps/orchestrator/lib/orchestrator/work_tree.ex`:

```elixir
defmodule Orchestrator.WorkTree do
  @moduledoc """
  Operations on a tree of work units.

  A work tree is a flat map of `%{id => WorkUnit}`. Tree structure
  is encoded via the `parent` field. DAG ordering is encoded via `blocked_by`.
  """

  alias Orchestrator.WorkUnit

  @type units :: %{String.t() => WorkUnit.t()}

  @doc "Returns all units that are ready to execute (pending, unblocked, not a parent grouping)."
  @spec ready_units(units()) :: [WorkUnit.t()]
  def ready_units(units) do
    parent_ids = parent_ids(units)

    units
    |> Map.values()
    |> Enum.filter(fn unit ->
      unit.id not in parent_ids and WorkUnit.ready?(unit, units)
    end)
  end

  @doc "Returns IDs of parents whose children are all in terminal status."
  @spec completed_parents(units()) :: [String.t()]
  def completed_parents(units) do
    parent_ids(units)
    |> Enum.filter(fn pid -> WorkUnit.parent_complete?(pid, units) end)
  end

  @doc "Returns true when every unit in the tree has terminal status."
  @spec root_complete?(units()) :: boolean()
  def root_complete?(units) do
    units
    |> Map.values()
    |> Enum.all?(fn unit -> unit.status in [:completed, :failed] end)
  end

  @doc "Returns output maps for leaf units (units with no children)."
  @spec leaf_outputs(units()) :: %{String.t() => map()}
  def leaf_outputs(units) do
    pids = parent_ids(units)

    units
    |> Map.values()
    |> Enum.reject(fn unit -> unit.id in pids end)
    |> Enum.filter(fn unit -> unit.output != nil end)
    |> Map.new(fn unit -> {unit.id, unit.output} end)
  end

  @doc "Returns counts by status."
  @spec stats(units()) :: %{total: integer(), pending: integer(), running: integer(), completed: integer(), failed: integer()}
  def stats(units) do
    initial = %{total: 0, pending: 0, running: 0, completed: 0, failed: 0}

    units
    |> Map.values()
    |> Enum.reduce(initial, fn unit, acc ->
      acc
      |> Map.update!(:total, &(&1 + 1))
      |> Map.update!(unit.status, &(&1 + 1))
    end)
  end

  # Returns the set of IDs that have at least one child.
  defp parent_ids(units) do
    units
    |> Map.values()
    |> Enum.map(& &1.parent)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> MapSet.new()
  end
end
```

**Step 4: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree_test.exs -v`
Expected: All pass

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_tree.ex apps/orchestrator/test/orchestrator/work_tree_test.exs
git commit -m "feat: add WorkTree module for tree-level operations"
```

---

## Task 4: Add WorkTree persistence

Replace `ExecutionGraph.Persistence` with tree-based persistence.

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/work_tree/persistence.ex`
- Create: `apps/orchestrator/test/orchestrator/work_tree/persistence_test.exs`

**Step 1: Write the failing tests**

```elixir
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
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree/persistence_test.exs -v`
Expected: Module not found

**Step 3: Write implementation**

Create `apps/orchestrator/lib/orchestrator/work_tree/persistence.ex`:

```elixir
defmodule Orchestrator.WorkTree.Persistence do
  @moduledoc """
  Persists work unit trees to disk.

  Storage: .i-love-you-3000/runs/<run-id>/work_tree.json
  """

  alias Orchestrator.WorkUnit

  @runs_dir ".i-love-you-3000/runs"

  @spec save(String.t(), String.t(), %{String.t() => WorkUnit.t()}) :: :ok
  def save(project_path, run_id, units) do
    run_dir = Path.join([project_path, @runs_dir, run_id])
    File.mkdir_p!(run_dir)

    data = Map.new(units, fn {id, unit} -> {id, WorkUnit.to_map(unit)} end)
    content = Jason.encode!(data, pretty: true)
    File.write!(Path.join(run_dir, "work_tree.json"), content)
    :ok
  end

  @spec load(String.t(), String.t()) :: {:ok, %{String.t() => WorkUnit.t()}} | {:error, :not_found | :invalid_json}
  def load(project_path, run_id) do
    path = Path.join([project_path, @runs_dir, run_id, "work_tree.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} ->
            units = Map.new(data, fn {id, map} -> {id, WorkUnit.from_map(map)} end)
            {:ok, units}
          {:error, _} -> {:error, :invalid_json}
        end
      {:error, _} -> {:error, :not_found}
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree/persistence_test.exs -v`
Expected: All pass

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_tree/persistence.ex apps/orchestrator/test/orchestrator/work_tree/persistence_test.exs
git commit -m "feat: add WorkTree.Persistence for tree-based run storage"
```

---

## Task 5: Update Events for work tree model

Replace parallel-group-centric events with tree-centric events.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/events.ex`

**Step 1: Write the new events module**

```elixir
defmodule Orchestrator.Events do
  @moduledoc """
  Event factory for pipeline events.

  These events are broadcast via PubSub and consumed by LiveView for UI updates.
  """

  @doc "A work unit started execution"
  def work_unit_started(run_id, unit_id, container_id) do
    {:work_unit_started, run_id, unit_id, container_id}
  end

  @doc "A work unit completed"
  def work_unit_completed(run_id, unit_id) do
    {:work_unit_completed, run_id, unit_id}
  end

  @doc "A work unit failed"
  def work_unit_failed(run_id, unit_id, error) do
    {:work_unit_failed, run_id, unit_id, error}
  end

  @doc "A parent grouping completed (all children terminal)"
  def grouping_complete(run_id, parent_id) do
    {:grouping_complete, run_id, parent_id}
  end

  @doc "New work units were added to the tree"
  def units_added(run_id, unit_ids) do
    {:units_added, run_id, unit_ids}
  end

  @doc "Pipeline run completed (root grouping done)"
  def run_complete(run_id, stats) do
    {:run_complete, run_id, stats}
  end
end
```

**Step 2: Run full test suite to check for compile errors**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix compile --warnings-as-errors 2>&1 | head -30`
Expected: Compile errors from callers of old event functions. Note which files need updating — they will be addressed in Task 7 (PipelineExecutor rewrite).

**Step 3: Commit (allow compile warnings for now)**

```bash
git add apps/orchestrator/lib/orchestrator/events.ex
git commit -m "feat: replace parallel group events with tree-based events"
```

---

## Task 6: Remove ParallelGroup and ExecutionGraph modules

These modules are replaced by `WorkUnit`, `WorkTree`, and `WorkTree.Persistence`.

**Files to delete:**
- `apps/orchestrator/lib/orchestrator/parallel_group.ex`
- `apps/orchestrator/test/orchestrator/parallel_group_test.exs`
- `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- `apps/orchestrator/test/orchestrator/execution_graph_test.exs`
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/parallel_group_panel.ex`

**Step 1: Delete the files**

```bash
git rm apps/orchestrator/lib/orchestrator/parallel_group.ex
git rm apps/orchestrator/test/orchestrator/parallel_group_test.exs
git rm -r apps/orchestrator/lib/orchestrator/execution_graph.ex
git rm -r apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex
git rm apps/orchestrator/test/orchestrator/execution_graph_test.exs
git rm apps/orchestrator_web/lib/orchestrator_web_web/live/components/parallel_group_panel.ex
```

**Step 2: Check for remaining references**

Run: `cd /home/stag/src/projects/i-love-you-3000 && grep -r "ParallelGroup\|ExecutionGraph\|parallel_group" --include="*.ex" -l`

This will list files still referencing the removed modules. These are the callers that Task 7 and Task 8 will update:
- `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` → Task 7
- `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex` → Task 8
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex` → Task 8
- `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex` → Task 8
- `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex` → Task 8

**Step 3: Commit**

```bash
git commit -m "remove: delete ParallelGroup, ExecutionGraph, and ParallelGroupPanel modules"
```

Note: The project will NOT compile after this step. That's expected — Tasks 7 and 8 will fix the callers.

---

## Task 7: Rewrite PipelineExecutor to use WorkTree

This is the largest task. Replace the three parallel tracking systems with a single work tree executor loop.

**Files:**
- Rewrite: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Rewrite: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing tests for the new executor**

The new executor has a simple interface:
- `start_link/1` with project_path, run_id, initial work units
- Greedy loop: find ready → spawn → complete → repeat
- Emits events on PubSub
- Stops when root_complete? or no ready units and no active agents

Write tests for:
1. Executor starts and picks up ready units
2. Executor advances when a unit completes (unblocks dependents)
3. Parent completion is detected and broadcast
4. Root completion stops the executor
5. Max concurrency is respected
6. Stop pipeline kills active agents

The test structure follows the existing pattern in `pipeline_executor_test.exs` (MockSupervisor approach).

**Step 2: Rewrite the executor**

New state struct:

```elixir
defstruct [
  :project_path,
  :run_id,
  :supervisor,
  :pubsub,
  :max_agents,
  :design_doc,
  :rebuild_task,
  :failed_node,
  status: :running,
  units: %{},           # %{id => WorkUnit}
  active: %{},          # %{container_id => unit_id}
  outputs: %{}           # %{unit_id => WorkOutput}
]
```

Key changes from current PipelineExecutor:
- **Remove:** `graph`, `active_nodes`, `node_outputs`, `active_workers`, `worker_outputs`, `pending_beads`, `completed_beads`
- **Remove:** All `ParallelGroup` references
- **Remove:** All `ExecutionGraph` references
- **Remove:** `handle_fan_out`, `spawn_bead_workers`, `handle_bead_completion`
- **Remove:** `schedule_work_units`, `handle_work_unit_completion`, `handle_unit_advance`, `handle_unit_exit`
- **Remove:** `find_exec_node_by_container`, `find_bead_by_container`
- **Remove:** Fake ID construction (`"pipeline-#{graph.id}-#{node.id}"` and `"#{run_id}-#{group_id}-#{unit.id}"`)
- **Replace** with: `schedule_ready_units` that calls `WorkTree.ready_units/1`, spawns up to `max_agents`, using real unit IDs

The `:sandbox_output` handler becomes:
1. Find unit by container_id in `active` map
2. Read output file
3. Call `WorkUnit.complete/2` or `WorkUnit.fail/2`
4. Remove from `active`
5. Check `WorkTree.completed_parents/1` → broadcast `grouping_complete`
6. Check `WorkTree.root_complete?/1` → broadcast `run_complete`, stop
7. Call `schedule_ready_units` to pick up newly unblocked work

Keep the image rebuild recovery path — this is an intentional code path. When a unit fails due to a missing tool:
1. Create an image-builder work unit blocked_by the failed unit
2. Create a retry work unit blocked_by the image-builder
3. Add both to the tree
4. The normal scheduling loop handles the rest

**Step 3: Run the tests**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs -v`
Expected: All pass

**Step 4: Run full test suite**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test`
Expected: Some failures in web tests (Task 8 will fix those)

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: rewrite PipelineExecutor to use WorkTree model"
```

---

## Task 8: Update UI to render work tree

Replace the flat node list + ParallelGroupPanel with a tree view.

**Files:**
- Rewrite: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_list_live.ex`

**Step 1: Rewrite PipelineProgress to render a tree**

Replace `ExecutionGraph` references with `WorkTree`/`WorkUnit` references. The component receives `units` (a `%{id => WorkUnit}` map) instead of `graph`.

Key changes:
- Remove: `sorted_nodes/1` (topological sort of ExecutionGraph)
- Remove: `compute_parallel_group_info/1`
- Remove: `get_group_nodes/2`, `find_path_node_types/3`
- Remove: `ParallelGroupPanel.render` call
- Remove: All `ExecutionGraph` and `ParallelGroup` aliases
- Add: `build_tree/1` that groups units by parent into a nested structure
- Add: Recursive `tree_node/1` component for collapsible nesting
- Keep: `graph_node_box` renamed to `unit_box` (same visual style)
- Keep: Status colors and dot indicators
- Keep: `select_node` event → `select_unit` (opens agent detail)
- Keep: Stop pipeline modal

**Step 2: Update PipelineDetailLive**

Replace all `graph` assign references with `units` assign:
- `assign(:graph, ...)` → `assign(:units, ...)`
- `ExecutionGraph.Persistence.get_active/1` → `WorkTree.Persistence.load/2`
- `GraphPersistence.save/2` → `WorkTree.Persistence.save/3`
- Remove `ParallelGroup` event handlers (`:work_unit_started` with group_id, `:work_unit_advanced`, `:parallel_group_finished`)
- Add new event handlers matching the new `Events` module
- Keep: Agent detail panel, chat panel, activity feed (these don't change)

**Step 3: Update PipelineStarter and PipelineListLive**

These reference `ExecutionGraph.Persistence.list_available_designs/1` and `list_runs/1`. Move `list_available_designs/1` to a utility module or keep it in `WorkTree.Persistence`. Update `list_runs/1` to load work trees instead of execution graphs.

**Step 4: Run full test suite**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test`
Expected: All pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: update UI to render work unit tree"
```

---

## Task 9: Update BeadsCoordinator to work with new model

The `Bead` struct and `BeadsCoordinator` need to align with the new WorkUnit model. `Bead` becomes the persistence format, `WorkUnit` is runtime.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/bead.ex`
- Modify: `apps/orchestrator/lib/orchestrator/beads_coordinator.ex`
- Modify: `apps/orchestrator/lib/orchestrator/beads_watcher.ex`

**Step 1: Update Bead to include new fields**

Add `type`, `data`, `output`, `error` fields to `Bead` so it can persist the full WorkUnit state. Add `Bead.to_work_unit/1` and `Bead.from_work_unit/1` conversion functions.

**Step 2: Update BeadsCoordinator**

The coordinator now serves as a bridge: it watches for bead file changes and converts them into work units for the executor.

**Step 3: Run tests**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/beads_coordinator_test.exs -v`
Expected: All pass

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/bead.ex apps/orchestrator/lib/orchestrator/beads_coordinator.ex apps/orchestrator/lib/orchestrator/beads_watcher.ex
git commit -m "feat: align Bead and BeadsCoordinator with WorkUnit model"
```

---

## Task 10: Final cleanup and verification

**Step 1: Search for any remaining references to removed concepts**

```bash
grep -r "ParallelGroup\|ExecutionGraph\|active_workers\|pending_beads\|completed_beads\|worker_outputs\|active_nodes\|node_outputs\|current_node\|fan_out\|fan_in" --include="*.ex" -l
```

Fix any remaining references.

**Step 2: Search for fabricated IDs**

```bash
grep -r "pipeline-#\|run_id.*group_id.*unit" --include="*.ex"
```

There should be zero results.

**Step 3: Run full test suite**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test`
Expected: All pass, zero warnings

**Step 4: Compile with warnings-as-errors**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix compile --warnings-as-errors`
Expected: Clean compile

**Step 5: Final commit**

```bash
git add -A
git commit -m "chore: final cleanup of unified work execution refactor"
```

---

## Removed Code Summary

| What | Where | Why |
|------|-------|-----|
| `ParallelGroup` module | `lib/orchestrator/parallel_group.ex` | Replaced by parent groupings in WorkUnit tree |
| `ParallelGroup` tests | `test/orchestrator/parallel_group_test.exs` | Tests for removed module |
| `ExecutionGraph` module | `lib/orchestrator/execution_graph.ex` | Replaced by WorkTree + blocked_by DAG |
| `ExecutionGraph.Persistence` | `lib/orchestrator/execution_graph/persistence.ex` | Replaced by WorkTree.Persistence |
| `ExecutionGraph` tests | `test/orchestrator/execution_graph_test.exs` | Tests for removed module |
| `ParallelGroupPanel` | `live/components/parallel_group_panel.ex` | Replaced by tree view in PipelineProgress |
| `active_nodes` state field | `pipeline_executor.ex:52` | Replaced by `active: %{container_id => unit_id}` |
| `node_outputs` state field | `pipeline_executor.ex:53` | Replaced by `outputs: %{unit_id => WorkOutput}` |
| `worker_outputs` state field | `pipeline_executor.ex:54` | Merged into `outputs` |
| `active_workers` state field | `pipeline_executor.ex:55` | Merged into `active` |
| `pending_beads` state field | `pipeline_executor.ex:56` | Ready units discovered dynamically via `WorkTree.ready_units/1` |
| `completed_beads` state field | `pipeline_executor.ex:57` | Completion tracked in WorkUnit status |
| `graph` state field | `pipeline_executor.ex:45` | Replaced by `units` map |
| `handle_fan_out/3` | `pipeline_executor.ex` | Fan-out is parent with multiple children |
| `spawn_bead_workers/2` | `pipeline_executor.ex` | Replaced by `schedule_ready_units` |
| `handle_bead_completion/3` | `pipeline_executor.ex` | Replaced by generic unit completion handler |
| `schedule_work_units/2` | `pipeline_executor.ex` | Replaced by `schedule_ready_units` |
| `handle_work_unit_completion/2` | `pipeline_executor.ex` | Replaced by generic unit completion handler |
| `handle_unit_advance/4` | `pipeline_executor.ex` | No assembly-line advancement; create dependent units instead |
| `handle_unit_exit/3` | `pipeline_executor.ex` | Unit completion is just `WorkUnit.complete/2` |
| `find_exec_node_by_container/2` | `pipeline_executor.ex` | Replaced by `active` map lookup |
| `find_bead_by_container/2` | `pipeline_executor.ex` | Replaced by `active` map lookup |
| Fake ID: `"pipeline-#{graph.id}-#{node.id}"` | `pipeline_executor.ex:661` | Real work unit IDs used throughout |
| Fake ID: `"#{run_id}-#{group_id}-#{unit.id}"` | `pipeline_executor.ex:1219` | Real work unit IDs used throughout |
