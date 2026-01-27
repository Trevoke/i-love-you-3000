# Parallel Workers Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Implement parallel groups that process units of work concurrently through assembly-line execution, with full UI visibility.

**Architecture:** Extend DAG schema with parallel group markers, create WorkUnit and ParallelGroup modules for state management, modify PipelineExecutor for assembly-line scheduling, and expand pipeline_progress.ex to render unit-level status.

**Tech Stack:** Elixir/Phoenix, LiveView, PubSub, JSON schema extensions

---

## Task 1: Create WorkUnit Struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/work_unit.ex`
- Test: `apps/orchestrator/test/orchestrator/work_unit_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/work_unit_test.exs
defmodule Orchestrator.WorkUnitTest do
  use ExUnit.Case, async: true

  alias Orchestrator.WorkUnit

  describe "new/2" do
    test "creates work unit with pending status at entry node" do
      unit = WorkUnit.new("unit-1", %{path: "beads/bead-1.md"}, "worker")

      assert unit.id == "unit-1"
      assert unit.data == %{path: "beads/bead-1.md"}
      assert unit.current_node == "worker"
      assert unit.status == :pending
      assert unit.container_id == nil
      assert unit.error == nil
    end
  end

  describe "start/2" do
    test "transitions from pending to running with container_id" do
      unit = WorkUnit.new("unit-1", %{}, "worker")
      started = WorkUnit.start(unit, "container-abc")

      assert started.status == :running
      assert started.container_id == "container-abc"
      assert started.started_at != nil
    end

    test "raises if not pending" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running}

      assert_raise ArgumentError, fn ->
        WorkUnit.start(unit, "container-abc")
      end
    end
  end

  describe "advance/2" do
    test "moves unit to next node and resets to pending" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running, container_id: "abc"}
      advanced = WorkUnit.advance(unit, "code-review")

      assert advanced.current_node == "code-review"
      assert advanced.status == :pending
      assert advanced.container_id == nil
    end
  end

  describe "complete/1" do
    test "marks running unit as completed" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "finish-dev") | status: :running}
      completed = WorkUnit.complete(unit)

      assert completed.status == :completed
      assert completed.completed_at != nil
    end
  end

  describe "fail/2" do
    test "marks running unit as failed with error" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :running}
      failed = WorkUnit.fail(unit, "Agent crashed")

      assert failed.status == :failed
      assert failed.error == "Agent crashed"
    end
  end

  describe "reset_for_retry/1" do
    test "resets failed unit to pending at current node" do
      unit = %WorkUnit{WorkUnit.new("unit-1", %{}, "worker") | status: :failed, error: "crash"}
      reset = WorkUnit.reset_for_retry(unit)

      assert reset.status == :pending
      assert reset.error == nil
      assert reset.current_node == "worker"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs`
Expected: FAIL with "module Orchestrator.WorkUnit is not available"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/work_unit.ex
defmodule Orchestrator.WorkUnit do
  @moduledoc """
  Represents a unit of work flowing through a parallel group.

  Each unit progresses independently through group nodes (assembly-line model).
  """

  @type status :: :pending | :running | :completed | :failed

  @type t :: %__MODULE__{
    id: String.t(),
    data: map(),
    current_node: String.t(),
    status: status(),
    container_id: String.t() | nil,
    started_at: DateTime.t() | nil,
    completed_at: DateTime.t() | nil,
    error: String.t() | nil
  }

  @enforce_keys [:id, :data, :current_node]
  defstruct [
    :id,
    :data,
    :current_node,
    status: :pending,
    container_id: nil,
    started_at: nil,
    completed_at: nil,
    error: nil
  ]

  @doc "Creates a new work unit at the entry node"
  @spec new(String.t(), map(), String.t()) :: t()
  def new(id, data, entry_node) do
    %__MODULE__{
      id: id,
      data: data,
      current_node: entry_node
    }
  end

  @doc "Starts the unit with a container"
  @spec start(t(), String.t()) :: t()
  def start(%__MODULE__{status: :pending} = unit, container_id) do
    %{unit | status: :running, container_id: container_id, started_at: DateTime.utc_now()}
  end

  def start(%__MODULE__{}, _container_id) do
    raise ArgumentError, "can only start a pending work unit"
  end

  @doc "Advances unit to next node"
  @spec advance(t(), String.t()) :: t()
  def advance(%__MODULE__{} = unit, next_node) do
    %{unit | current_node: next_node, status: :pending, container_id: nil}
  end

  @doc "Marks unit as completed (exited the group)"
  @spec complete(t()) :: t()
  def complete(%__MODULE__{status: :running} = unit) do
    %{unit | status: :completed, completed_at: DateTime.utc_now()}
  end

  @doc "Marks unit as failed with error"
  @spec fail(t(), String.t()) :: t()
  def fail(%__MODULE__{status: :running} = unit, error) do
    %{unit | status: :failed, error: error}
  end

  @doc "Resets failed unit for retry"
  @spec reset_for_retry(t()) :: t()
  def reset_for_retry(%__MODULE__{status: :failed} = unit) do
    %{unit | status: :pending, error: nil, container_id: nil}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs`
Expected: PASS (6 tests, 0 failures)

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_unit.ex apps/orchestrator/test/orchestrator/work_unit_test.exs
git commit -m "feat: add WorkUnit struct for parallel group units"
```

---

## Task 2: Create ParallelGroup Module

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/parallel_group.ex`
- Test: `apps/orchestrator/test/orchestrator/parallel_group_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/parallel_group_test.exs
defmodule Orchestrator.ParallelGroupTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ParallelGroup
  alias Orchestrator.WorkUnit

  describe "new/4" do
    test "creates parallel group with config and empty units" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)

      assert group.id == "bead-processing"
      assert group.entry_node == "worker"
      assert group.exit_node == "finish-dev"
      assert group.max_concurrency == 3
      assert group.work_units == %{}
    end
  end

  describe "add_units/2" do
    test "creates work units from items at entry node" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)
      items = [
        %{id: "unit-1", data: %{path: "a.md"}},
        %{id: "unit-2", data: %{path: "b.md"}}
      ]

      updated = ParallelGroup.add_units(group, items)

      assert map_size(updated.work_units) == 2
      assert updated.work_units["unit-1"].current_node == "worker"
      assert updated.work_units["unit-2"].data == %{path: "b.md"}
    end
  end

  describe "next_runnable/1" do
    test "returns pending units up to available capacity" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])

      runnable = ParallelGroup.next_runnable(group)

      assert length(runnable) == 2
      assert Enum.all?(runnable, &(&1.status == :pending))
    end

    test "respects max_concurrency with running units" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])

      # Start one unit
      updated = ParallelGroup.start_unit(group, "u1", "container-1")

      runnable = ParallelGroup.next_runnable(updated)

      # Only 1 slot available (2 max - 1 running)
      assert length(runnable) == 1
    end

    test "returns empty when at capacity" do
      group = ParallelGroup.new("g", "worker", "finish", 1)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      assert ParallelGroup.next_runnable(group) == []
    end
  end

  describe "start_unit/3" do
    test "marks unit as running with container" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

      updated = ParallelGroup.start_unit(group, "u1", "container-abc")

      assert updated.work_units["u1"].status == :running
      assert updated.work_units["u1"].container_id == "container-abc"
    end
  end

  describe "advance_unit/3" do
    test "moves unit to next node" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      updated = ParallelGroup.advance_unit(group, "u1", "code-review")

      assert updated.work_units["u1"].current_node == "code-review"
      assert updated.work_units["u1"].status == :pending
    end
  end

  describe "complete_unit/2" do
    test "marks unit as completed when at exit node" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "finish")
      |> ParallelGroup.start_unit("u1", "c2")

      updated = ParallelGroup.complete_unit(group, "u1")

      assert updated.work_units["u1"].status == :completed
    end
  end

  describe "fail_unit/3" do
    test "marks unit as failed" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      updated = ParallelGroup.fail_unit(group, "u1", "timeout")

      assert updated.work_units["u1"].status == :failed
      assert updated.work_units["u1"].error == "timeout"
    end
  end

  describe "retry_unit/2" do
    test "resets failed unit to pending" do
      group = ParallelGroup.new("g", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.fail_unit("u1", "crash")

      updated = ParallelGroup.retry_unit(group, "u1")

      assert updated.work_units["u1"].status == :pending
      assert updated.work_units["u1"].error == nil
    end
  end

  describe "status/1" do
    test "returns :pending when no units started" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

      assert ParallelGroup.status(group) == :pending
    end

    test "returns :running when any unit running" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      assert ParallelGroup.status(group) == :running
    end

    test "returns :completed when all units completed" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "f")
      |> ParallelGroup.start_unit("u1", "c2")
      |> ParallelGroup.complete_unit("u1")

      assert ParallelGroup.status(group) == :completed
    end

    test "returns :partial_failure when some failed, all done" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")
      |> ParallelGroup.fail_unit("u1", "err")
      |> ParallelGroup.advance_unit("u2", "f")
      |> ParallelGroup.start_unit("u2", "c3")
      |> ParallelGroup.complete_unit("u2")

      assert ParallelGroup.status(group) == :partial_failure
    end
  end

  describe "stats/1" do
    test "returns counts by status" do
      group = ParallelGroup.new("g", "w", "f", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")

      stats = ParallelGroup.stats(group)

      assert stats.total == 3
      assert stats.pending == 1
      assert stats.running == 2
      assert stats.completed == 0
      assert stats.failed == 0
    end
  end

  describe "find_unit_by_container/2" do
    test "returns unit with matching container_id" do
      group = ParallelGroup.new("g", "w", "f", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "container-abc")

      unit = ParallelGroup.find_unit_by_container(group, "container-abc")

      assert unit.id == "u1"
    end

    test "returns nil when not found" do
      group = ParallelGroup.new("g", "w", "f", 2)

      assert ParallelGroup.find_unit_by_container(group, "nope") == nil
    end
  end

  describe "units_at_node/2" do
    test "returns units currently at given node" do
      group = ParallelGroup.new("g", "worker", "finish", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.advance_unit("u1", "code-review")

      at_worker = ParallelGroup.units_at_node(group, "worker")
      at_review = ParallelGroup.units_at_node(group, "code-review")

      assert length(at_worker) == 2
      assert length(at_review) == 1
      assert hd(at_review).id == "u1"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/parallel_group_test.exs`
Expected: FAIL with "module Orchestrator.ParallelGroup is not available"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/parallel_group.ex
defmodule Orchestrator.ParallelGroup do
  @moduledoc """
  Manages a parallel group - a marked subgraph that processes work units concurrently.

  Units flow through group nodes independently (assembly-line model).
  """

  alias Orchestrator.WorkUnit

  @type status :: :pending | :running | :completed | :partial_failure | :failed

  @type t :: %__MODULE__{
    id: String.t(),
    entry_node: String.t(),
    exit_node: String.t(),
    max_concurrency: pos_integer(),
    work_units: %{String.t() => WorkUnit.t()}
  }

  @enforce_keys [:id, :entry_node, :exit_node, :max_concurrency]
  defstruct [
    :id,
    :entry_node,
    :exit_node,
    :max_concurrency,
    work_units: %{}
  ]

  @doc "Creates a new parallel group"
  @spec new(String.t(), String.t(), String.t(), pos_integer()) :: t()
  def new(id, entry_node, exit_node, max_concurrency) do
    %__MODULE__{
      id: id,
      entry_node: entry_node,
      exit_node: exit_node,
      max_concurrency: max_concurrency
    }
  end

  @doc "Adds work units from producer output"
  @spec add_units(t(), [%{id: String.t(), data: map()}]) :: t()
  def add_units(%__MODULE__{} = group, items) do
    units =
      items
      |> Enum.map(fn %{id: id, data: data} ->
        {id, WorkUnit.new(id, data, group.entry_node)}
      end)
      |> Map.new()

    %{group | work_units: Map.merge(group.work_units, units)}
  end

  @doc "Returns pending units that can be started (up to available capacity)"
  @spec next_runnable(t()) :: [WorkUnit.t()]
  def next_runnable(%__MODULE__{} = group) do
    running_count = count_running(group)
    available = max(0, group.max_concurrency - running_count)

    group.work_units
    |> Map.values()
    |> Enum.filter(&(&1.status == :pending))
    |> Enum.take(available)
  end

  @doc "Starts a unit with container"
  @spec start_unit(t(), String.t(), String.t()) :: t()
  def start_unit(%__MODULE__{} = group, unit_id, container_id) do
    update_unit(group, unit_id, &WorkUnit.start(&1, container_id))
  end

  @doc "Advances unit to next node"
  @spec advance_unit(t(), String.t(), String.t()) :: t()
  def advance_unit(%__MODULE__{} = group, unit_id, next_node) do
    update_unit(group, unit_id, &WorkUnit.advance(&1, next_node))
  end

  @doc "Completes a unit (exited the group)"
  @spec complete_unit(t(), String.t()) :: t()
  def complete_unit(%__MODULE__{} = group, unit_id) do
    update_unit(group, unit_id, &WorkUnit.complete/1)
  end

  @doc "Fails a unit"
  @spec fail_unit(t(), String.t(), String.t()) :: t()
  def fail_unit(%__MODULE__{} = group, unit_id, error) do
    update_unit(group, unit_id, &WorkUnit.fail(&1, error))
  end

  @doc "Retries a failed unit"
  @spec retry_unit(t(), String.t()) :: t()
  def retry_unit(%__MODULE__{} = group, unit_id) do
    update_unit(group, unit_id, &WorkUnit.reset_for_retry/1)
  end

  @doc "Returns overall group status"
  @spec status(t()) :: status()
  def status(%__MODULE__{work_units: units}) when map_size(units) == 0, do: :pending

  def status(%__MODULE__{} = group) do
    stats = stats(group)

    cond do
      stats.running > 0 -> :running
      stats.pending > 0 -> :running
      stats.failed > 0 and stats.completed > 0 -> :partial_failure
      stats.failed > 0 -> :failed
      stats.completed == stats.total -> :completed
      true -> :pending
    end
  end

  @doc "Returns counts by status"
  @spec stats(t()) :: %{total: integer(), pending: integer(), running: integer(), completed: integer(), failed: integer()}
  def stats(%__MODULE__{work_units: units}) do
    initial = %{total: 0, pending: 0, running: 0, completed: 0, failed: 0}

    Enum.reduce(units, initial, fn {_id, unit}, acc ->
      acc
      |> Map.update!(:total, &(&1 + 1))
      |> Map.update!(unit.status, &(&1 + 1))
    end)
  end

  @doc "Finds unit by container_id"
  @spec find_unit_by_container(t(), String.t()) :: WorkUnit.t() | nil
  def find_unit_by_container(%__MODULE__{work_units: units}, container_id) do
    units
    |> Map.values()
    |> Enum.find(&(&1.container_id == container_id))
  end

  @doc "Returns units at a specific node"
  @spec units_at_node(t(), String.t()) :: [WorkUnit.t()]
  def units_at_node(%__MODULE__{work_units: units}, node_id) do
    units
    |> Map.values()
    |> Enum.filter(&(&1.current_node == node_id))
  end

  # Private helpers

  defp count_running(%__MODULE__{work_units: units}) do
    units
    |> Map.values()
    |> Enum.count(&(&1.status == :running))
  end

  defp update_unit(%__MODULE__{} = group, unit_id, fun) do
    case Map.get(group.work_units, unit_id) do
      nil -> group
      unit -> %{group | work_units: Map.put(group.work_units, unit_id, fun.(unit))}
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/parallel_group_test.exs`
Expected: PASS (15 tests, 0 failures)

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/parallel_group.ex apps/orchestrator/test/orchestrator/parallel_group_test.exs
git commit -m "feat: add ParallelGroup module for group state management"
```

---

## Task 3: Extend DAG Schema for Parallel Groups

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/dag.ex`
- Test: `apps/orchestrator/test/orchestrator/dag_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/dag_test.exs`:

```elixir
describe "parallel groups" do
  test "parses produces_work flag on nodes" do
    json = ~s|{
      "nodes": [
        {"id": "create-beads", "agent_config": "create-beads", "produces_work": true}
      ],
      "edges": []
    }|

    dag = DAG.from_json(json)
    node = hd(dag.nodes)

    assert node.produces_work == true
  end

  test "parses parallel_group field on nodes" do
    json = ~s|{
      "nodes": [
        {"id": "worker", "agent_config": "worker", "parallel_group": "bead-processing"}
      ],
      "edges": []
    }|

    dag = DAG.from_json(json)
    node = hd(dag.nodes)

    assert node.parallel_group == "bead-processing"
  end

  test "parses parallel_groups section" do
    json = ~s|{
      "nodes": [],
      "edges": [],
      "parallel_groups": {
        "bead-processing": {
          "max_concurrency": 3,
          "entry_node": "worker",
          "exit_node": "finish-dev"
        }
      }
    }|

    dag = DAG.from_json(json)

    assert map_size(dag.parallel_groups) == 1
    group = dag.parallel_groups["bead-processing"]
    assert group.max_concurrency == 3
    assert group.entry_node == "worker"
    assert group.exit_node == "finish-dev"
  end

  test "roundtrips parallel group config through save/load" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create", agent_config: "create", produces_work: true},
        %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
      ],
      edges: [%DAG.Edge{from: "create", to: "worker"}],
      parallel_groups: %{
        "pg1" => %DAG.ParallelGroupConfig{
          max_concurrency: 2,
          entry_node: "worker",
          exit_node: "worker"
        }
      }
    }

    project_dir = System.tmp_dir!() |> Path.join("dag_pg_test_#{:rand.uniform(100_000)}")
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000"))

    :ok = DAG.save(project_dir, dag)
    {:ok, loaded} = DAG.load(project_dir)

    assert loaded.parallel_groups["pg1"].max_concurrency == 2
    assert hd(loaded.nodes).produces_work == true
    assert List.last(loaded.nodes).parallel_group == "pg1"

    File.rm_rf!(project_dir)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/dag_test.exs --only "parallel groups"`
Expected: FAIL with "parallel_groups" or "produces_work" not recognized

**Step 3: Write minimal implementation**

Update `apps/orchestrator/lib/orchestrator/dag.ex`:

1. Add `ParallelGroupConfig` struct:

```elixir
defmodule Orchestrator.DAG.ParallelGroupConfig do
  @moduledoc "Configuration for a parallel group"

  @type t :: %__MODULE__{
    max_concurrency: pos_integer(),
    entry_node: String.t(),
    exit_node: String.t()
  }

  @enforce_keys [:max_concurrency, :entry_node, :exit_node]
  defstruct [:max_concurrency, :entry_node, :exit_node]
end
```

2. Update `DAG.Node` struct to add fields:

```elixir
defstruct [
  :id,
  :name,
  :description,
  :agent_config,
  :prompt,
  produces_work: false,
  parallel_group: nil
]
```

3. Update `DAG` struct:

```elixir
defstruct [
  nodes: [],
  edges: [],
  parallel_groups: %{}
]
```

4. Update `from_map/1` to parse new fields:

```elixir
def from_map(map) do
  nodes = Enum.map(map["nodes"] || [], fn n ->
    %Node{
      id: n["id"],
      name: n["name"],
      description: n["description"],
      agent_config: n["agent_config"],
      prompt: n["prompt"],
      produces_work: n["produces_work"] || false,
      parallel_group: n["parallel_group"]
    }
  end)

  edges = # ... existing code ...

  parallel_groups =
    (map["parallel_groups"] || %{})
    |> Enum.map(fn {id, config} ->
      {id, %ParallelGroupConfig{
        max_concurrency: config["max_concurrency"],
        entry_node: config["entry_node"],
        exit_node: config["exit_node"]
      }}
    end)
    |> Map.new()

  %DAG{nodes: nodes, edges: edges, parallel_groups: parallel_groups}
end
```

5. Update `to_map/1` to serialize new fields:

```elixir
def to_map(%DAG{} = dag) do
  nodes = Enum.map(dag.nodes, fn n ->
    base = %{
      "id" => n.id,
      "name" => n.name,
      "description" => n.description,
      "agent_config" => n.agent_config,
      "prompt" => n.prompt
    }

    base
    |> maybe_put("produces_work", n.produces_work, false)
    |> maybe_put("parallel_group", n.parallel_group, nil)
  end)

  edges = # ... existing code ...

  parallel_groups =
    dag.parallel_groups
    |> Enum.map(fn {id, config} ->
      {id, %{
        "max_concurrency" => config.max_concurrency,
        "entry_node" => config.entry_node,
        "exit_node" => config.exit_node
      }}
    end)
    |> Map.new()

  %{"nodes" => nodes, "edges" => edges, "parallel_groups" => parallel_groups}
end

defp maybe_put(map, _key, value, default) when value == default, do: map
defp maybe_put(map, key, value, _default), do: Map.put(map, key, value)
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/dag_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/dag.ex apps/orchestrator/test/orchestrator/dag_test.exs
git commit -m "feat: extend DAG schema with parallel_groups and produces_work"
```

---

## Task 4: Add Parallel Group Serialization to WorkUnit and ParallelGroup

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/work_unit.ex`
- Modify: `apps/orchestrator/lib/orchestrator/parallel_group.ex`
- Update tests for both modules

**Step 1: Write the failing tests**

Add to `work_unit_test.exs`:

```elixir
describe "serialization" do
  test "to_map/1 serializes work unit" do
    unit = WorkUnit.new("u1", %{path: "a.md"}, "worker")
    |> WorkUnit.start("container-1")

    map = WorkUnit.to_map(unit)

    assert map["id"] == "u1"
    assert map["data"] == %{"path" => "a.md"}
    assert map["current_node"] == "worker"
    assert map["status"] == "running"
    assert map["container_id"] == "container-1"
  end

  test "from_map/1 deserializes work unit" do
    map = %{
      "id" => "u1",
      "data" => %{"path" => "a.md"},
      "current_node" => "worker",
      "status" => "running",
      "container_id" => "c1"
    }

    unit = WorkUnit.from_map(map)

    assert unit.id == "u1"
    assert unit.status == :running
    assert unit.container_id == "c1"
  end
end
```

Add to `parallel_group_test.exs`:

```elixir
describe "serialization" do
  test "to_map/1 serializes parallel group" do
    group = ParallelGroup.new("pg1", "worker", "finish", 3)
    |> ParallelGroup.add_units([%{id: "u1", data: %{}}])

    map = ParallelGroup.to_map(group)

    assert map["id"] == "pg1"
    assert map["max_concurrency"] == 3
    assert map_size(map["work_units"]) == 1
  end

  test "from_map/1 deserializes parallel group" do
    map = %{
      "id" => "pg1",
      "entry_node" => "worker",
      "exit_node" => "finish",
      "max_concurrency" => 2,
      "work_units" => %{
        "u1" => %{
          "id" => "u1",
          "data" => %{},
          "current_node" => "worker",
          "status" => "pending"
        }
      }
    }

    group = ParallelGroup.from_map(map)

    assert group.id == "pg1"
    assert group.max_concurrency == 2
    assert group.work_units["u1"].status == :pending
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs apps/orchestrator/test/orchestrator/parallel_group_test.exs`
Expected: FAIL with "to_map/1 is undefined"

**Step 3: Write minimal implementation**

Add to `work_unit.ex`:

```elixir
@doc "Serializes to map for persistence"
@spec to_map(t()) :: map()
def to_map(%__MODULE__{} = unit) do
  %{
    "id" => unit.id,
    "data" => stringify_keys(unit.data),
    "current_node" => unit.current_node,
    "status" => Atom.to_string(unit.status),
    "container_id" => unit.container_id,
    "started_at" => datetime_to_string(unit.started_at),
    "completed_at" => datetime_to_string(unit.completed_at),
    "error" => unit.error
  }
end

@doc "Deserializes from map"
@spec from_map(map()) :: t()
def from_map(map) do
  %__MODULE__{
    id: map["id"],
    data: map["data"] || %{},
    current_node: map["current_node"],
    status: String.to_existing_atom(map["status"]),
    container_id: map["container_id"],
    started_at: string_to_datetime(map["started_at"]),
    completed_at: string_to_datetime(map["completed_at"]),
    error: map["error"]
  }
end

defp stringify_keys(map) when is_map(map) do
  Map.new(map, fn {k, v} -> {to_string(k), v} end)
end

defp datetime_to_string(nil), do: nil
defp datetime_to_string(dt), do: DateTime.to_iso8601(dt)

defp string_to_datetime(nil), do: nil
defp string_to_datetime(s), do: DateTime.from_iso8601(s) |> elem(1)
```

Add to `parallel_group.ex`:

```elixir
@doc "Serializes to map for persistence"
@spec to_map(t()) :: map()
def to_map(%__MODULE__{} = group) do
  %{
    "id" => group.id,
    "entry_node" => group.entry_node,
    "exit_node" => group.exit_node,
    "max_concurrency" => group.max_concurrency,
    "work_units" => group.work_units
    |> Enum.map(fn {id, unit} -> {id, WorkUnit.to_map(unit)} end)
    |> Map.new()
  }
end

@doc "Deserializes from map"
@spec from_map(map()) :: t()
def from_map(map) do
  work_units =
    (map["work_units"] || %{})
    |> Enum.map(fn {id, unit_map} -> {id, WorkUnit.from_map(unit_map)} end)
    |> Map.new()

  %__MODULE__{
    id: map["id"],
    entry_node: map["entry_node"],
    exit_node: map["exit_node"],
    max_concurrency: map["max_concurrency"],
    work_units: work_units
  }
end
```

**Step 4: Run tests to verify they pass**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs apps/orchestrator/test/orchestrator/parallel_group_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_unit.ex apps/orchestrator/lib/orchestrator/parallel_group.ex apps/orchestrator/test/orchestrator/work_unit_test.exs apps/orchestrator/test/orchestrator/parallel_group_test.exs
git commit -m "feat: add serialization to WorkUnit and ParallelGroup"
```

---

## Task 5: Add Parallel Groups to ExecutionGraph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Test: Update existing tests

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/execution_graph_test.exs`:

```elixir
describe "parallel groups in execution graph" do
  test "from_template/2 carries over parallel_groups from DAG" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create", agent_config: "create", produces_work: true},
        %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
      ],
      edges: [%DAG.Edge{from: "create", to: "worker"}],
      parallel_groups: %{
        "pg1" => %DAG.ParallelGroupConfig{
          max_concurrency: 3,
          entry_node: "worker",
          exit_node: "worker"
        }
      }
    }

    graph = ExecutionGraph.from_template(dag, "run-123")

    assert map_size(graph.parallel_groups) == 1
    assert graph.parallel_groups["pg1"].max_concurrency == 3
  end

  test "nodes preserve produces_work and parallel_group fields" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create", agent_config: "create", produces_work: true},
        %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
      ],
      edges: [],
      parallel_groups: %{}
    }

    graph = ExecutionGraph.from_template(dag, "run-123")
    nodes = Map.values(graph.nodes)

    create_node = Enum.find(nodes, &(&1.node_type == "create"))
    worker_node = Enum.find(nodes, &(&1.node_type == "worker"))

    assert create_node.produces_work == true
    assert worker_node.parallel_group == "pg1"
  end

  test "activate_parallel_group/3 creates work units from producer output" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create", agent_config: "create", produces_work: true},
        %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
      ],
      edges: [%DAG.Edge{from: "create", to: "worker"}],
      parallel_groups: %{
        "pg1" => %DAG.ParallelGroupConfig{
          max_concurrency: 2,
          entry_node: "worker",
          exit_node: "worker"
        }
      }
    }

    graph = ExecutionGraph.from_template(dag, "run-123")

    items = [
      %{id: "bead-1", data: %{path: "a.md"}},
      %{id: "bead-2", data: %{path: "b.md"}}
    ]

    updated = ExecutionGraph.activate_parallel_group(graph, "pg1", items)

    assert updated.parallel_groups["pg1"].work_units["bead-1"].status == :pending
    assert updated.parallel_groups["pg1"].work_units["bead-2"].current_node == "worker"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --only "parallel groups"`
Expected: FAIL

**Step 3: Write minimal implementation**

1. Update `ExecutionGraph.Node` struct:

```elixir
defstruct [
  :id,
  :node_type,
  :agent_config,
  :prompt,
  :status,
  :container_id,
  :started_at,
  :completed_at,
  :output,
  :error,
  produces_work: false,
  parallel_group: nil
]
```

2. Update `ExecutionGraph` struct:

```elixir
defstruct [
  :id,
  :template_source,
  :commit_sha,
  :started_at,
  :completed_at,
  nodes: %{},
  edges: [],
  root_node: nil,
  parallel_groups: %{}
]
```

3. Update `from_template/2`:

```elixir
def from_template(%DAG{} = dag, run_id) do
  # ... existing node creation code ...
  # Add to each node creation:
  produces_work: dag_node.produces_work,
  parallel_group: dag_node.parallel_group

  # Add parallel groups (convert from DAG config to runtime ParallelGroup)
  parallel_groups =
    dag.parallel_groups
    |> Enum.map(fn {id, config} ->
      {id, ParallelGroup.new(id, config.entry_node, config.exit_node, config.max_concurrency)}
    end)
    |> Map.new()

  %ExecutionGraph{
    # ... existing fields ...
    parallel_groups: parallel_groups
  }
end
```

4. Add `activate_parallel_group/3`:

```elixir
@doc "Activates a parallel group with work items from producer"
def activate_parallel_group(%__MODULE__{} = graph, group_id, items) do
  case Map.get(graph.parallel_groups, group_id) do
    nil -> graph
    group ->
      updated_group = ParallelGroup.add_units(group, items)
      %{graph | parallel_groups: Map.put(graph.parallel_groups, group_id, updated_group)}
  end
end
```

5. Update `Persistence` module to serialize parallel groups.

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat: add parallel groups to ExecutionGraph"
```

---

## Task 6: Define PubSub Events for Parallel Groups

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/events.ex`
- Test: `apps/orchestrator/test/orchestrator/events_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/events_test.exs
defmodule Orchestrator.EventsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Events

  describe "work unit events" do
    test "work_unit_started/4 creates proper event tuple" do
      event = Events.work_unit_started("run-1", "pg1", "unit-1", "worker", "container-abc")

      assert event == {:work_unit_started, "run-1", "pg1", "unit-1", "worker", "container-abc"}
    end

    test "work_unit_advanced/5 creates proper event tuple" do
      event = Events.work_unit_advanced("run-1", "pg1", "unit-1", "worker", "code-review")

      assert event == {:work_unit_advanced, "run-1", "pg1", "unit-1", "worker", "code-review"}
    end

    test "work_unit_finished/4 creates proper event tuple" do
      event = Events.work_unit_finished("run-1", "pg1", "unit-1", :completed)

      assert event == {:work_unit_finished, "run-1", "pg1", "unit-1", :completed}
    end

    test "parallel_group_finished/3 creates proper event tuple" do
      stats = %{total: 5, completed: 4, failed: 1}
      event = Events.parallel_group_finished("run-1", "pg1", stats)

      assert event == {:parallel_group_finished, "run-1", "pg1", stats}
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/events_test.exs`
Expected: FAIL with "module Orchestrator.Events is not available"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/events.ex
defmodule Orchestrator.Events do
  @moduledoc """
  Event factory for pipeline and parallel group events.

  These events are broadcast via PubSub and consumed by LiveView for UI updates.
  """

  @doc "Unit started execution at a node"
  def work_unit_started(run_id, group_id, unit_id, node_id, container_id) do
    {:work_unit_started, run_id, group_id, unit_id, node_id, container_id}
  end

  @doc "Unit advanced from one node to next"
  def work_unit_advanced(run_id, group_id, unit_id, from_node, to_node) do
    {:work_unit_advanced, run_id, group_id, unit_id, from_node, to_node}
  end

  @doc "Unit finished (completed or failed)"
  def work_unit_finished(run_id, group_id, unit_id, status) do
    {:work_unit_finished, run_id, group_id, unit_id, status}
  end

  @doc "Parallel group finished processing all units"
  def parallel_group_finished(run_id, group_id, stats) do
    {:parallel_group_finished, run_id, group_id, stats}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/events_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/events.ex apps/orchestrator/test/orchestrator/events_test.exs
git commit -m "feat: add Events module for parallel group PubSub events"
```

---

## Task 7: Add Parallel Group Scheduling to PipelineExecutor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `pipeline_executor_test.exs`:

```elixir
describe "parallel group execution" do
  setup do
    # Create test project with parallel group DAG
    project_dir = System.tmp_dir!() |> Path.join("pg_executor_test_#{:rand.uniform(100_000)}")
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/agents"))
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/pipeline-outputs"))
    File.mkdir_p!(Path.join(project_dir, "docs/plans"))

    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create-beads", agent_config: "create-beads", produces_work: true},
        %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"},
        %DAG.Node{id: "merge", agent_config: "merge"}
      ],
      edges: [
        %DAG.Edge{from: "create-beads", to: "worker"},
        %DAG.Edge{from: "worker", to: "merge"}
      ],
      parallel_groups: %{
        "pg1" => %DAG.ParallelGroupConfig{
          max_concurrency: 2,
          entry_node: "worker",
          exit_node: "worker"
        }
      }
    }
    DAG.save(project_dir, dag)

    File.write!(Path.join(project_dir, "docs/plans/test.md"), "# Test")

    on_exit(fn -> File.rm_rf!(project_dir) end)

    %{project_dir: project_dir}
  end

  test "activates parallel group when producer node completes", %{project_dir: project_dir} do
    # Write producer output
    output_path = Path.join(project_dir, ".i-love-you-3000/pipeline-outputs/create-beads.json")
    File.write!(output_path, Jason.encode!(%{
      "items" => [
        %{"id" => "bead-1", "data" => %{"path" => "a.md"}},
        %{"id" => "bead-2", "data" => %{"path" => "b.md"}}
      ]
    }))

    {:ok, pid} = PipelineExecutor.start_link(
      project_path: project_dir,
      design_doc: "docs/plans/test.md"
    )

    # Wait for graph to be created
    :timer.sleep(100)

    state = :sys.get_state(pid)

    # Simulate producer node completion by sending agent_stopped
    # (In real scenario, SandboxSupervisor broadcasts this)
    create_node = state.graph.nodes |> Map.values() |> Enum.find(&(&1.node_type == "create-beads"))
    send(pid, {:agent_stopped, create_node.container_id})

    :timer.sleep(100)

    updated_state = :sys.get_state(pid)

    # Parallel group should be activated
    assert map_size(updated_state.graph.parallel_groups["pg1"].work_units) == 2
  end

  test "respects max_concurrency when spawning units", %{project_dir: project_dir} do
    # ... similar test checking that only max_concurrency units run at once
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --only "parallel group"`
Expected: FAIL

**Step 3: Write minimal implementation**

Update `PipelineExecutor`:

1. Add detection of producer node completion:

```elixir
defp handle_graph_node_completion(state, container_id) do
  case find_exec_node_by_container(state, container_id) do
    nil -> state
    exec_node ->
      # Read output
      output = read_node_output(state.project_path, exec_node.node_type)

      # Check if this is a producer node
      if exec_node.produces_work do
        handle_producer_completion(state, exec_node, output)
      else
        # Existing completion logic
        advance_normal_node(state, exec_node, output)
      end
  end
end

defp handle_producer_completion(state, exec_node, output) do
  # Find which parallel group this feeds into
  items = output["items"] || []

  # Find the group by checking edges from this node
  next_node_id = find_next_node(state.graph, exec_node.id)
  next_node = get_in(state.graph.nodes, [next_node_id])

  case next_node && next_node.parallel_group do
    nil ->
      # Not feeding a parallel group, normal flow
      advance_normal_node(state, exec_node, output)

    group_id ->
      # Activate the parallel group
      graph = ExecutionGraph.mark_completed(state.graph, exec_node.id, output)
      graph = ExecutionGraph.activate_parallel_group(graph, group_id, items)

      state = %{state | graph: graph}

      # Start scheduling work units
      schedule_work_units(state, group_id)
  end
end
```

2. Add work unit scheduling:

```elixir
defp schedule_work_units(state, group_id) do
  group = state.graph.parallel_groups[group_id]
  runnable = ParallelGroup.next_runnable(group)

  Enum.reduce(runnable, state, fn unit, acc_state ->
    spawn_work_unit(acc_state, group_id, unit)
  end)
end

defp spawn_work_unit(state, group_id, unit) do
  # Get node config for current_node
  node = find_node_by_type(state.graph, unit.current_node)

  # Spawn agent
  {:ok, container} = SandboxSupervisor.spawn_worker(
    state.supervisor,
    %{
      agent_config: node.agent_config,
      work_unit_id: unit.id,
      work_unit_data: unit.data
    }
  )

  # Update group state
  graph = update_in(
    state.graph.parallel_groups[group_id],
    &ParallelGroup.start_unit(&1, unit.id, container.id)
  )

  # Broadcast event
  broadcast_event(state, Events.work_unit_started(
    state.run_id, group_id, unit.id, unit.current_node, container.id
  ))

  %{state | graph: graph}
end
```

3. Add work unit completion handling:

```elixir
defp handle_work_unit_completion(state, container_id) do
  # Find which group and unit this container belongs to
  {group_id, unit} = find_work_unit_by_container(state, container_id)

  case unit do
    nil -> state
    unit ->
      group = state.graph.parallel_groups[group_id]

      # Read output
      output = read_work_unit_output(state.project_path, unit.id)

      if output["error"] do
        handle_work_unit_failure(state, group_id, unit, output["error"])
      else
        handle_work_unit_success(state, group_id, unit, output)
      end
  end
end

defp handle_work_unit_success(state, group_id, unit, output) do
  group = state.graph.parallel_groups[group_id]
  next_node = find_next_group_node(state.graph, group, unit.current_node)

  graph = if next_node do
    # Advance to next node in group
    update_in(
      state.graph.parallel_groups[group_id],
      &ParallelGroup.advance_unit(&1, unit.id, next_node)
    )
  else
    # Unit exits the group
    update_in(
      state.graph.parallel_groups[group_id],
      &ParallelGroup.complete_unit(&1, unit.id)
    )
  end

  state = %{state | graph: graph}

  # Broadcast appropriate event
  if next_node do
    broadcast_event(state, Events.work_unit_advanced(
      state.run_id, group_id, unit.id, unit.current_node, next_node
    ))
  else
    broadcast_event(state, Events.work_unit_finished(
      state.run_id, group_id, unit.id, :completed
    ))
  end

  # Check if group is done
  state = check_group_completion(state, group_id)

  # Schedule more work
  schedule_work_units(state, group_id)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: add parallel group scheduling to PipelineExecutor"
```

---

## Task 8: Add Parallel Group UI Component

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/parallel_group_panel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/components/parallel_group_panel_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/components/parallel_group_panel_test.exs
defmodule OrchestratorWebWeb.Components.ParallelGroupPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias Orchestrator.ParallelGroup
  alias Orchestrator.WorkUnit

  describe "render/1" do
    test "renders group header with stats" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "code-review", "finish-dev"]
      )

      assert html =~ "bead-processing"
      assert html =~ "2/3"  # active/max
      assert html =~ "0/3"  # done/total
    end

    test "renders nodes with active units" do
      group = ParallelGroup.new("pg", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "worker"
      assert html =~ "u1"
      assert html =~ "running"
    end

    test "shows queued count for nodes with pending units" do
      group = ParallelGroup.new("pg", "worker", "finish", 1)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "2 queued"
    end

    test "shows failed units with error indicator" do
      group = ParallelGroup.new("pg", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.fail_unit("u1", "timeout")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "failed"
      assert html =~ "u1"
    end

    test "collapsed view shows summary only" do
      group = ParallelGroup.new("pg", "worker", "finish", 3)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: false,
        nodes: ["worker", "finish"]
      )

      assert html =~ "1/3"  # concurrency
      refute html =~ "u1"   # no unit details
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/parallel_group_panel_test.exs`
Expected: FAIL with module not available

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/components/parallel_group_panel.ex
defmodule OrchestratorWebWeb.Components.ParallelGroupPanel do
  @moduledoc """
  Renders a parallel group with its work units organized by node.
  """
  use Phoenix.Component

  alias Orchestrator.ParallelGroup

  attr :group, ParallelGroup, required: true
  attr :expanded, :boolean, default: true
  attr :nodes, :list, required: true

  def render(assigns) do
    stats = ParallelGroup.stats(assigns.group)
    running_count = stats.running

    assigns = assign(assigns,
      stats: stats,
      running_count: running_count
    )

    ~H"""
    <div class="parallel-group border rounded-lg bg-gray-50 p-3">
      <div class="group-header flex justify-between items-center cursor-pointer"
           phx-click="toggle_group" phx-value-group={@group.id}>
        <div class="flex items-center gap-2">
          <span class="text-lg font-medium"><%= @group.id %></span>
          <span class="text-sm text-gray-500">
            <%= @running_count %>/<%= @group.max_concurrency %> active
          </span>
        </div>
        <div class="flex items-center gap-2">
          <span class="text-sm">
            <%= @stats.completed %>/<%= @stats.total %> done
          </span>
          <%= if @stats.failed > 0 do %>
            <span class="text-red-500 text-sm"><%= @stats.failed %> failed</span>
          <% end %>
        </div>
      </div>

      <%= if @expanded do %>
        <div class="group-nodes mt-3 space-y-2 pl-4 border-l-2 border-gray-200">
          <%= for node <- @nodes do %>
            <.node_row
              node={node}
              units={ParallelGroup.units_at_node(@group, node)}
              group_id={@group.id}
            />
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  defp node_row(assigns) do
    running = Enum.filter(assigns.units, &(&1.status == :running))
    pending = Enum.filter(assigns.units, &(&1.status == :pending))
    failed = Enum.filter(assigns.units, &(&1.status == :failed))

    assigns = assign(assigns, running: running, pending: pending, failed: failed)

    ~H"""
    <div class="node-row">
      <div class="flex items-center gap-2">
        <span class={"w-2 h-2 rounded-full #{node_status_color(@running, @pending)}"} />
        <span class="font-medium"><%= @node %></span>
      </div>

      <div class="pl-6 space-y-1">
        <%= for unit <- @running do %>
          <div class="flex items-center gap-2 text-sm">
            <span class="text-blue-500 animate-pulse">●</span>
            <span phx-click="select_unit"
                  phx-value-group={@group_id}
                  phx-value-unit={unit.id}
                  class="cursor-pointer hover:underline">
              <%= unit.id %>
            </span>
            <span class="text-gray-400">running</span>
          </div>
        <% end %>

        <%= for unit <- @failed do %>
          <div class="flex items-center gap-2 text-sm">
            <span class="text-red-500">✗</span>
            <span><%= unit.id %></span>
            <span class="text-red-400">failed</span>
            <button phx-click="retry_unit"
                    phx-value-group={@group_id}
                    phx-value-unit={unit.id}
                    class="text-xs text-blue-500 hover:underline">
              retry
            </button>
          </div>
        <% end %>

        <%= if length(@pending) > 0 do %>
          <div class="text-sm text-gray-400">
            (<%= length(@pending) %> queued)
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp node_status_color(running, _pending) when length(running) > 0, do: "bg-blue-500"
  defp node_status_color(_, pending) when length(pending) > 0, do: "bg-gray-300"
  defp node_status_color(_, _), do: "bg-gray-200"
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/parallel_group_panel_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/parallel_group_panel.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/parallel_group_panel_test.exs
git commit -m "feat: add ParallelGroupPanel LiveComponent for group visualization"
```

---

## Task 9: Integrate Parallel Group Panel into Pipeline Progress

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Test: Update component tests

**Step 1: Write the failing test**

Add to pipeline_progress tests:

```elixir
describe "parallel group rendering" do
  test "renders parallel group inline when group is active" do
    # Create graph with active parallel group
    group = ParallelGroup.new("pg1", "worker", "finish", 2)
    |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
    |> ParallelGroup.start_unit("u1", "c1")

    graph = %ExecutionGraph{
      id: "run-123",
      nodes: %{
        "n1" => %ExecutionGraph.Node{id: "n1", node_type: "create", status: :completed, produces_work: true},
        "n2" => %ExecutionGraph.Node{id: "n2", node_type: "worker", status: :pending, parallel_group: "pg1"},
        "n3" => %ExecutionGraph.Node{id: "n3", node_type: "finish", status: :pending, parallel_group: "pg1"},
        "n4" => %ExecutionGraph.Node{id: "n4", node_type: "merge", status: :pending}
      },
      edges: [],
      parallel_groups: %{"pg1" => group}
    }

    html = render_component(&OrchestratorWebWeb.Components.PipelineProgress.render/1,
      graph: graph,
      selected_node: nil
    )

    # Should show the parallel group panel
    assert html =~ "pg1"
    assert html =~ "1/2"  # concurrency
    assert html =~ "u1"   # active unit
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`
Expected: FAIL

**Step 3: Write minimal implementation**

Update `pipeline_progress.ex`:

```elixir
def render(assigns) do
  # Group nodes by parallel_group
  {regular_nodes, group_nodes} = partition_nodes(assigns.graph)

  assigns = assign(assigns,
    regular_nodes: regular_nodes,
    group_nodes: group_nodes
  )

  ~H"""
  <div class="pipeline-progress">
    <%= for node <- @regular_nodes do %>
      <%= if should_show_group_before?(node, @graph) do %>
        <.live_component
          module={OrchestratorWebWeb.Components.ParallelGroupPanel}
          id={"group-#{get_group_id(node, @graph)}"}
          group={get_group(node, @graph)}
          expanded={true}
          nodes={get_group_nodes(node, @graph)}
        />
      <% end %>

      <%= unless in_parallel_group?(node) do %>
        <.graph_node_box node={node} selected={@selected_node == node.id} />
      <% end %>
    <% end %>
  </div>
  """
end

defp partition_nodes(graph) do
  nodes = sorted_nodes(graph)

  regular = Enum.reject(nodes, &(&1.parallel_group != nil))
  grouped = Enum.filter(nodes, &(&1.parallel_group != nil))

  {regular, grouped}
end

defp should_show_group_before?(node, graph) do
  # Show group panel at the entry node position
  # ...
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
git commit -m "feat: integrate ParallelGroupPanel into PipelineProgress"
```

---

## Task 10: Handle PubSub Events in PipelineDetailLive

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs`

**Step 1: Write the failing test**

```elixir
describe "parallel group events" do
  test "updates UI when work_unit_started event received", %{conn: conn, project_path: project_path} do
    # Setup graph with parallel group
    run = create_run_with_parallel_group(project_path)

    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run.id}")
    html = render(view)

    # Initially no running units shown
    refute html =~ "unit-1"

    # Simulate PubSub event
    send(view.pid, {:work_unit_started, run.id, "pg1", "unit-1", "worker", "container-1"})

    html = render(view)

    # Now unit should be visible
    assert html =~ "unit-1"
    assert html =~ "running"
  end

  test "updates UI when work_unit_advanced event received", %{conn: conn, project_path: project_path} do
    # ...
  end

  test "updates stats when work_unit_finished event received", %{conn: conn, project_path: project_path} do
    # ...
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs --only "parallel group"`
Expected: FAIL

**Step 3: Write minimal implementation**

Add to `pipeline_detail_live.ex`:

```elixir
def handle_info({:work_unit_started, run_id, group_id, unit_id, node_id, container_id}, socket) do
  if socket.assigns.run_id == run_id do
    graph = update_in(
      socket.assigns.graph.parallel_groups[group_id],
      &ParallelGroup.start_unit(&1, unit_id, container_id)
    )
    {:noreply, assign(socket, graph: graph)}
  else
    {:noreply, socket}
  end
end

def handle_info({:work_unit_advanced, run_id, group_id, unit_id, _from, to_node}, socket) do
  if socket.assigns.run_id == run_id do
    graph = update_in(
      socket.assigns.graph.parallel_groups[group_id],
      &ParallelGroup.advance_unit(&1, unit_id, to_node)
    )
    {:noreply, assign(socket, graph: graph)}
  else
    {:noreply, socket}
  end
end

def handle_info({:work_unit_finished, run_id, group_id, unit_id, status}, socket) do
  if socket.assigns.run_id == run_id do
    graph = case status do
      :completed ->
        update_in(
          socket.assigns.graph.parallel_groups[group_id],
          &ParallelGroup.complete_unit(&1, unit_id)
        )
      :failed ->
        # Error is handled separately via work_unit_failed event
        socket.assigns.graph
    end
    {:noreply, assign(socket, graph: graph)}
  else
    {:noreply, socket}
  end
end

def handle_info({:parallel_group_finished, run_id, group_id, _stats}, socket) do
  if socket.assigns.run_id == run_id do
    # Refresh graph from persistence to get final state
    {:ok, graph} = ExecutionGraph.Persistence.load(socket.assigns.project_path, run_id)
    {:noreply, assign(socket, graph: graph)}
  else
    {:noreply, socket}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs
git commit -m "feat: handle parallel group PubSub events in PipelineDetailLive"
```

---

## Task 11: Add Retry Unit Handler

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex`
- Modify: `apps/orchestrator/lib/orchestrator/pipelines.ex`
- Test: Integration tests

**Step 1: Write the failing test**

```elixir
describe "retry_unit event" do
  test "clicking retry on failed unit requeues it", %{conn: conn, project_path: project_path} do
    run = create_run_with_failed_unit(project_path)

    {:ok, view, _html} = live(conn, "/projects/test-project/runs/#{run.id}")
    html = render(view)

    assert html =~ "failed"

    # Click retry button
    view
    |> element("[phx-click='retry_unit'][phx-value-unit='unit-1']")
    |> render_click()

    html = render(view)

    # Unit should now be pending/running
    refute html =~ "failed"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs --only retry`
Expected: FAIL

**Step 3: Write minimal implementation**

Add to `pipeline_detail_live.ex`:

```elixir
def handle_event("retry_unit", %{"group" => group_id, "unit" => unit_id}, socket) do
  run_id = socket.assigns.run_id

  case Orchestrator.Pipelines.retry_work_unit(run_id, group_id, unit_id) do
    :ok ->
      # Graph will update via PubSub events
      {:noreply, socket}

    {:error, reason} ->
      {:noreply, put_flash(socket, :error, "Failed to retry: #{reason}")}
  end
end
```

Add to `pipelines.ex`:

```elixir
@doc "Retries a failed work unit in a parallel group"
def retry_work_unit(run_id, group_id, unit_id) do
  case find(run_id) do
    {:ok, pid} ->
      GenServer.call(pid, {:retry_work_unit, group_id, unit_id})

    :not_found ->
      {:error, :pipeline_not_running}
  end
end
```

Add to `pipeline_executor.ex`:

```elixir
def handle_call({:retry_work_unit, group_id, unit_id}, _from, state) do
  case get_in(state.graph.parallel_groups, [group_id, :work_units, unit_id]) do
    nil ->
      {:reply, {:error, :unit_not_found}, state}

    %{status: :failed} ->
      graph = update_in(
        state.graph.parallel_groups[group_id],
        &ParallelGroup.retry_unit(&1, unit_id)
      )

      state = %{state | graph: graph}
      state = schedule_work_units(state, group_id)

      {:reply, :ok, state}

    _ ->
      {:reply, {:error, :unit_not_failed}, state}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_detail_live_test.exs`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex apps/orchestrator/lib/orchestrator/pipelines.ex apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "feat: add retry handler for failed work units"
```

---

## Task 12: Run Full Test Suite and Fix Regressions

**Files:**
- Potentially any files with test failures

**Step 1: Run full test suite**

Run: `mix test`

**Step 2: Fix any regressions**

Address any test failures caused by the new code:
- Update tests that depend on old DAG/ExecutionGraph structure
- Fix any type mismatches
- Ensure backward compatibility for graphs without parallel groups

**Step 3: Verify all tests pass**

Run: `mix test`
Expected: All tests pass

**Step 4: Commit**

```bash
git add -A
git commit -m "test: fix regressions from parallel workers implementation"
```

---

## Summary

This plan implements parallel groups with assembly-line execution in 12 tasks:

| Task | Description | Key Files |
|------|-------------|-----------|
| 1 | WorkUnit struct | `work_unit.ex` |
| 2 | ParallelGroup module | `parallel_group.ex` |
| 3 | DAG schema extensions | `dag.ex` |
| 4 | Serialization for persistence | `work_unit.ex`, `parallel_group.ex` |
| 5 | ExecutionGraph integration | `execution_graph.ex`, `persistence.ex` |
| 6 | PubSub event definitions | `events.ex` |
| 7 | PipelineExecutor scheduling | `pipeline_executor.ex` |
| 8 | ParallelGroupPanel component | `parallel_group_panel.ex` |
| 9 | PipelineProgress integration | `pipeline_progress.ex` |
| 10 | PubSub event handling in LiveView | `pipeline_detail_live.ex` |
| 11 | Retry failed units | `pipeline_detail_live.ex`, `pipelines.ex` |
| 12 | Full test suite verification | All files |

Each task follows TDD: write failing test, implement minimal code, verify pass, commit.
