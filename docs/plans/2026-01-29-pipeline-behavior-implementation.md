# Pipeline Behavior Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Implement fan-out expansion, assembly-line per-bead chains, assessor agents, layered context passing, fan-in with failure approval, image rebuild as tree units, topological UI ordering, and live growth events -- bringing the pipeline executor in line with the behavior spec at `docs/plans/2026-01-29-pipeline-behavior-spec.md`.

**Architecture:** The pipeline executor already runs a greedy scheduling loop over a flat `%{id => WorkUnit}` map. We add fan-out expansion as a post-completion hook that inserts new children into the map, cap scheduling per parent group, layer context by unit role, and sort the UI topologically. All changes are additive to existing structs and modules.

**Tech Stack:** Elixir, Phoenix LiveView, PubSub, GenServer, ExUnit

**Spec reference:** `docs/plans/2026-01-29-pipeline-behavior-spec.md` (Sections 1-8)

---

## Task 1: Fan-Out Expansion Module

**Why:** The executor currently ignores `fan_out`/`fan_in` edge flags entirely (spec Section 2). We need a module that takes a completed fan-out source unit's output and expands the entry node into a parent grouping with per-bead child chains.

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/fan_out.ex`
- Test: `apps/orchestrator/test/orchestrator/fan_out_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/fan_out_test.exs
defmodule Orchestrator.FanOutTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{FanOut, WorkUnit, DAG}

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

  describe "expand/4" do
    test "transforms entry node into parent with per-bead child chains" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create-beads", name: "Create Beads"},
          %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %DAG.Node{id: "code-review", name: "Code Review", agent_config: "review-agent"},
          %DAG.Node{id: "finish", name: "Finish", agent_config: "finish-agent"}
        ],
        edges: [
          %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
          %DAG.Edge{from: "worker", to: "code-review"},
          %DAG.Edge{from: "code-review", to: "finish", fan_in: true}
        ]
      }

      beads = [
        %{"id" => "bead-1", "title" => "Auth module"},
        %{"id" => "bead-2", "title" => "Database layer"}
      ]

      units = units_map([
        make_unit("create-beads", status: :completed, output: %{"beads" => beads}),
        make_unit("worker", blocked_by: ["create-beads"]),
        make_unit("code-review", blocked_by: ["worker"]),
        make_unit("finish", blocked_by: ["code-review"])
      ])

      {:ok, new_units, added_ids} = FanOut.expand(units, dag, "create-beads", beads)

      # worker should now be a parent grouping (no longer executable)
      assert new_units["worker"].parent == nil  # root-level parent

      # Should have 4 children (2 beads x 2 chain nodes: worker + code-review)
      children = new_units
        |> Map.values()
        |> Enum.filter(& &1.parent == "worker")
      assert length(children) == 4

      # Each bead has worker and code-review steps
      bead1_worker = new_units["bead-1-worker"]
      assert bead1_worker != nil
      assert bead1_worker.parent == "worker"
      assert "create-beads" in bead1_worker.blocked_by

      bead1_review = new_units["bead-1-code-review"]
      assert bead1_review != nil
      assert bead1_review.parent == "worker"
      assert "bead-1-worker" in bead1_review.blocked_by

      # finish should now be blocked by the parent "worker" (not original "code-review")
      assert new_units["finish"].blocked_by == ["worker"]

      # added_ids should list all new children
      assert length(added_ids) == 4
    end

    test "child units carry bead data in their data field" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "source", name: "Source"},
          %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %DAG.Node{id: "end", name: "End"}
        ],
        edges: [
          %DAG.Edge{from: "source", to: "worker", fan_out: true},
          %DAG.Edge{from: "worker", to: "end", fan_in: true}
        ]
      }

      beads = [%{"id" => "bead-1", "title" => "Fix login", "description" => "Fix the login bug"}]

      units = units_map([
        make_unit("source", status: :completed),
        make_unit("worker", blocked_by: ["source"]),
        make_unit("end", blocked_by: ["worker"])
      ])

      {:ok, new_units, _ids} = FanOut.expand(units, dag, "source", beads)

      bead_unit = new_units["bead-1-worker"]
      assert bead_unit.data["bead_id"] == "bead-1"
      assert bead_unit.data["bead_title"] == "Fix login"
      assert bead_unit.data["bead_description"] == "Fix the login bug"
    end

    test "handles single-node fan-out group (no chain)" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "source", name: "Source"},
          %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %DAG.Node{id: "end", name: "End"}
        ],
        edges: [
          %DAG.Edge{from: "source", to: "worker", fan_out: true},
          %DAG.Edge{from: "worker", to: "end", fan_in: true}
        ]
      }

      beads = [
        %{"id" => "b1", "title" => "B1"},
        %{"id" => "b2", "title" => "B2"},
        %{"id" => "b3", "title" => "B3"}
      ]

      units = units_map([
        make_unit("source", status: :completed),
        make_unit("worker", blocked_by: ["source"]),
        make_unit("end", blocked_by: ["worker"])
      ])

      {:ok, new_units, added_ids} = FanOut.expand(units, dag, "source", beads)

      # 3 children under worker parent
      children = new_units |> Map.values() |> Enum.filter(& &1.parent == "worker")
      assert length(children) == 3
      assert length(added_ids) == 3

      # Each child blocked by source
      Enum.each(["b1-worker", "b2-worker", "b3-worker"], fn id ->
        assert "source" in new_units[id].blocked_by
      end)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/fan_out_test.exs --trace`
Expected: FAIL with "module Orchestrator.FanOut is not available"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/fan_out.ex
defmodule Orchestrator.FanOut do
  @moduledoc """
  Expands a fan-out boundary into per-bead child chains.

  When a fan-out source completes, this module:
  1. Identifies the nodes between fan-out and fan-in edges
  2. Transforms the entry node into a parent grouping
  3. Creates per-bead child chains replicating the interior nodes
  4. Updates blocked_by for the fan-in target node
  """

  alias Orchestrator.{WorkUnit, DAG}

  @doc """
  Expands a fan-out group after `source_id` completes.

  Returns {:ok, updated_units, added_unit_ids} or {:error, reason}.
  """
  @spec expand(map(), DAG.t(), String.t(), [map()]) :: {:ok, map(), [String.t()]} | {:error, term()}
  def expand(units, dag, source_id, beads) do
    # Find the fan-out edge from source
    fan_out_edge = Enum.find(dag.edges, & &1.from == source_id and &1.fan_out)

    if fan_out_edge == nil do
      {:error, :no_fan_out_edge}
    else
      entry_node_id = fan_out_edge.to

      # Walk edges from entry to fan-in to find the interior chain
      chain_node_ids = collect_chain(dag, entry_node_id)

      # Find the fan-in target (node after fan-in edge)
      fan_in_edge = Enum.find(dag.edges, & &1.fan_in)
      fan_in_target_id = if fan_in_edge, do: fan_in_edge.to, else: nil

      # Build node config map for chain nodes
      node_configs = Map.new(dag.nodes, & {&1.id, &1})

      # Create children for each bead
      {all_new_units, all_added_ids} =
        Enum.reduce(beads, {%{}, []}, fn bead, {new_units_acc, ids_acc} ->
          bead_id = bead["id"]

          {chain_units, chain_ids} =
            chain_node_ids
            |> Enum.with_index()
            |> Enum.map(fn {node_id, idx} ->
              child_id = "#{bead_id}-#{node_id}"
              dag_node = Map.get(node_configs, node_id)

              blocked_by =
                if idx == 0 do
                  [source_id]
                else
                  prev_node_id = Enum.at(chain_node_ids, idx - 1)
                  ["#{bead_id}-#{prev_node_id}"]
                end

              unit = WorkUnit.new(%{
                id: child_id,
                title: "#{bead["title"]} - #{dag_node && dag_node.name || node_id}",
                type: :implement,
                parent: entry_node_id,
                blocked_by: blocked_by,
                data: %{
                  "agent_config" => dag_node && dag_node.agent_config,
                  "bead_id" => bead_id,
                  "bead_title" => bead["title"],
                  "bead_description" => bead["description"],
                  "chain_node" => node_id
                }
              })

              {child_id, unit}
            end)
            |> Enum.unzip()

          new_map = Map.new(Enum.zip(chain_ids, chain_units))
          {Map.merge(new_units_acc, new_map), ids_acc ++ chain_ids}
        end)

      # Update the entry node to be a parent grouping (mark as completed so it doesn't execute)
      entry_unit = Map.get(units, entry_node_id)
      updated_entry = %{entry_unit | status: :pending}  # stays pending, skipped by ready_units since it has children

      # Update the fan-in target to be blocked by the parent entry node
      updated_units = Map.merge(units, all_new_units)
      updated_units = Map.put(updated_units, entry_node_id, updated_entry)

      updated_units =
        if fan_in_target_id && Map.has_key?(updated_units, fan_in_target_id) do
          target = updated_units[fan_in_target_id]
          # Replace chain node references with parent entry node
          new_blocked = (target.blocked_by -- chain_node_ids) |> Kernel.++([entry_node_id]) |> Enum.uniq()
          Map.put(updated_units, fan_in_target_id, %{target | blocked_by: new_blocked})
        else
          updated_units
        end

      {:ok, updated_units, all_added_ids}
    end
  end

  # Walk edges from entry node collecting the chain until we hit a fan_in edge
  defp collect_chain(dag, start_id) do
    edge_map = Map.new(dag.edges, & {&1.from, &1})
    do_collect_chain(start_id, edge_map, [])
  end

  defp do_collect_chain(node_id, edge_map, acc) do
    acc = acc ++ [node_id]
    case Map.get(edge_map, node_id) do
      %{fan_in: true} -> acc  # Stop at fan-in edge (don't include target)
      %{to: nil} -> acc       # End of DAG
      %{to: next_id} -> do_collect_chain(next_id, edge_map, acc)
      nil -> acc              # No outgoing edge
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/fan_out_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/fan_out.ex apps/orchestrator/test/orchestrator/fan_out_test.exs
git commit -m "feat: add FanOut expansion module

Transforms fan-out entry nodes into parent groupings with per-bead
child chains. Each bead gets a chain replicating nodes between
fan-out and fan-in boundaries."
```

---

## Task 2: Wire Fan-Out Expansion into PipelineExecutor

**Why:** The executor's `handle_unit_completion` (line 540) doesn't check for fan-out edges. After a unit completes, we need to check if its outgoing edge is `fan_out: true`, read beads from the output, and call `FanOut.expand/4`.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (lines 252-284 init, lines 540-633 handle_unit_completion)
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `pipeline_executor_test.exs`:

```elixir
describe "fan-out expansion on completion" do
  setup %{project_path: project_path} do
    run_id = "test-run-fanout"
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    # Save a DAG with fan-out edges
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "test-agent"},
        %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
        %DAG.Node{id: "finish", name: "Finish", agent_config: "finish-agent"}
      ],
      edges: [
        %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
        %DAG.Edge{from: "worker", to: "finish", fan_in: true}
      ]
    }
    DAG.save(project_path, dag)

    %{run_id: run_id, outputs_dir: outputs_dir}
  end

  test "expands fan-out on source completion and emits units_added", %{
    project_path: project_path,
    outputs_dir: outputs_dir,
    run_id: run_id
  } do
    pubsub_name = :"TestPubSub#{System.unique_integer([:positive])}"
    start_supervised!({Phoenix.PubSub, name: pubsub_name})
    project_id = Path.basename(project_path)
    Phoenix.PubSub.subscribe(pubsub_name, "pipeline:#{project_id}")

    # Write fan-out source output with beads list
    File.write!(
      Path.join(outputs_dir, "create-beads.json"),
      Jason.encode!(%{
        "beads" => [
          %{"id" => "bead-1", "title" => "Auth"},
          %{"id" => "bead-2", "title" => "Database"}
        ]
      })
    )

    # Set up units: create-beads running, worker and finish pending
    unit_cb = WorkUnit.new(%{id: "create-beads", title: "Create Beads", type: :implement, data: %{agent_config: "test-agent"}})
    unit_cb = WorkUnit.start(unit_cb, "container-abc")
    unit_w = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, blocked_by: ["create-beads"], data: %{agent_config: "dev-agent"}})
    unit_f = WorkUnit.new(%{id: "finish", title: "Finish", type: :implement, blocked_by: ["worker"], data: %{agent_config: "finish-agent"}})
    units = %{"create-beads" => unit_cb, "worker" => unit_w, "finish" => unit_f}

    state = build_state(%{
      project_path: project_path,
      pubsub: pubsub_name,
      run_id: run_id,
      units: units,
      active: %{"container-abc" => "create-beads"}
    })

    {:noreply, new_state} =
      PipelineExecutor.test_handle_unit_completion(state, "container-abc", "create-beads", :success)

    # Should have expanded: worker is now a parent, 2 child units created
    assert map_size(new_state.units) > 3
    children = new_state.units |> Map.values() |> Enum.filter(& &1.parent == "worker")
    assert length(children) == 2

    # finish should be blocked by "worker" (the parent)
    assert "worker" in new_state.units["finish"].blocked_by

    # units_added event should have been broadcast
    assert_receive {:pipeline_event, ^run_id, {:units_added, ^run_id, added_ids}}
    assert length(added_ids) == 2
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test fan-out expansion"`
Expected: FAIL (no fan-out expansion happening)

**Step 3: Write minimal implementation**

Modify `pipeline_executor.ex`:

1. Store the DAG in executor state (add `dag` field to struct at line 33).
2. In `init/1` (line 263), save the loaded `dag` in state.
3. In `handle_unit_completion` success branch (line 581-608), after marking unit complete, call `maybe_expand_fan_out/2`.

```elixir
# Add to struct (line 33):
#   :dag,

# In init/1, after loading dag (line 264):
#   Save dag in state: dag: dag

# New private function:
defp maybe_expand_fan_out(state, completed_unit_id) do
  dag = state.dag
  # Find fan-out edge where completed unit is the source
  fan_out_edge = Enum.find(dag.edges, fn edge ->
    edge.from == completed_unit_id and edge.fan_out
  end)

  if fan_out_edge do
    # Read beads from the completed unit's output
    output = state.outputs[completed_unit_id]
    beads = get_in(output.result, ["beads"]) || []

    if beads != [] do
      case Orchestrator.FanOut.expand(state.units, dag, completed_unit_id, beads) do
        {:ok, new_units, added_ids} ->
          TreePersistence.save(state.project_path, state.run_id, new_units)
          broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
          %{state | units: new_units}

        {:error, reason} ->
          Logger.warning("Fan-out expansion failed: #{inspect(reason)}")
          state
      end
    else
      state
    end
  else
    state
  end
end
```

Insert `state = maybe_expand_fan_out(new_state, unit_id)` in the success branch after creating WorkOutput, before the completed_parents check.

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: wire fan-out expansion into executor completion handler

After a unit completes, checks if its outgoing DAG edge has fan_out: true.
If so, reads beads from output, expands entry node into parent grouping,
and broadcasts units_added event."
```

---

## Task 3: Max Concurrency Per Fan-Out Group

**Why:** Spec Section 2 says `max_concurrency` caps how many children of a fan-out parent can run simultaneously. Currently `handle_info(:schedule_ready)` at line 382 only respects the global `max_agents` limit.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/work_tree.ex` (add `ready_units/2` with concurrency limits)
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (pass DAG config to ready_units)
- Test: `apps/orchestrator/test/orchestrator/work_tree_test.exs`

**Step 1: Write the failing test**

Add to `work_tree_test.exs`:

```elixir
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
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree_test.exs --trace -t "test caps children"`
Expected: FAIL (ready_units/2 doesn't exist)

**Step 3: Write minimal implementation**

Add to `work_tree.ex`:

```elixir
@doc "Returns ready units, respecting per-parent concurrency limits."
@spec ready_units(units(), map()) :: [WorkUnit.t()]
def ready_units(units, concurrency_limits) when map_size(concurrency_limits) == 0 do
  ready_units(units)
end

def ready_units(units, concurrency_limits) do
  all_ready = ready_units(units)

  # Group ready units by parent
  {parented, unparented} = Enum.split_with(all_ready, & &1.parent != nil)
  by_parent = Enum.group_by(parented, & &1.parent)

  # For each parent with a concurrency limit, cap the ready count
  capped =
    Enum.flat_map(by_parent, fn {parent_id, ready_children} ->
      case Map.get(concurrency_limits, parent_id) do
        nil ->
          ready_children

        max ->
          # Count currently running children of this parent
          running_count =
            units
            |> Map.values()
            |> Enum.count(fn u -> u.parent == parent_id and u.status == :running end)

          slots = max(max - running_count, 0)
          Enum.take(ready_children, slots)
      end
    end)

  unparented ++ capped
end
```

Update `pipeline_executor.ex` `handle_info(:schedule_ready)` to call `WorkTree.ready_units(state.units, build_concurrency_limits(state))` and add:

```elixir
defp build_concurrency_limits(state) do
  case state.dag do
    %{parallel_groups: groups} when map_size(groups) > 0 ->
      Map.new(groups, fn {_id, config} -> {config.entry_node, config.max_concurrency} end)
    _ ->
      %{}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/work_tree_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_tree.ex apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/work_tree_test.exs
git commit -m "feat: add per-parent concurrency limits to scheduling

WorkTree.ready_units/2 accepts concurrency limits per parent ID.
Executor builds limits from DAG parallel_groups config and passes
them to the scheduling loop."
```

---

## Task 4: Layered Context Passing

**Why:** Spec Section 4 defines three context layers. Currently `build_context_prompt/1` (line 172) dumps all outputs for every unit. Fan-out children should see bead-specific data. Fan-in nodes should see collected child outputs.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (rewrite `build_context_prompt`)
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `pipeline_executor_test.exs`:

```elixir
describe "layered context passing" do
  test "fan-out child gets bead-specific data and chain predecessor output" do
    child_unit = WorkUnit.new(%{
      id: "bead-1-code-review",
      title: "Auth - Code Review",
      type: :review,
      parent: "worker",
      blocked_by: ["bead-1-worker"],
      data: %{
        "bead_id" => "bead-1",
        "bead_title" => "Auth module",
        "chain_node" => "code-review",
        "agent_config" => "review-agent"
      }
    })

    state = %{
      design_doc: "docs/designs/feature.md",
      run_id: "test-run-ctx",
      units: %{
        "bead-1-worker" => WorkUnit.new(%{id: "bead-1-worker", type: :implement, parent: "worker", data: %{}}),
        "bead-1-code-review" => child_unit,
        "worker" => WorkUnit.new(%{id: "worker", type: :implement, data: %{}}),
        "create-beads" => WorkUnit.new(%{id: "create-beads", type: :implement, data: %{}, status: :completed})
      },
      outputs: %{
        "create-beads" => WorkOutput.new(%{work_unit_id: "create-beads", status: :success, result: %{"plan" => "..."}}),
        "bead-1-worker" => WorkOutput.new(%{work_unit_id: "bead-1-worker", status: :success, result: %{"code" => "impl.ex"}})
      }
    }

    context = PipelineExecutor.build_context_prompt(state, child_unit)

    assert context =~ "bead-1"
    assert context =~ "Auth module"
    assert context =~ "bead-1-worker"
    refute context =~ "bead-2"  # Should not see other bead's data
  end

  test "fan-in node gets collected outputs from all children" do
    fan_in_unit = WorkUnit.new(%{
      id: "finish",
      title: "Finish",
      type: :complete,
      blocked_by: ["worker"],
      data: %{agent_config: "finish-agent"}
    })

    state = %{
      design_doc: "docs/designs/feature.md",
      run_id: "test-run-ctx2",
      units: %{
        "worker" => WorkUnit.new(%{id: "worker", type: :implement, data: %{}}),
        "bead-1-worker" => WorkUnit.new(%{id: "bead-1-worker", type: :implement, parent: "worker", data: %{}, status: :completed}),
        "bead-2-worker" => WorkUnit.new(%{id: "bead-2-worker", type: :implement, parent: "worker", data: %{}, status: :completed}),
        "finish" => fan_in_unit
      },
      outputs: %{
        "bead-1-worker" => WorkOutput.new(%{work_unit_id: "bead-1-worker", status: :success, result: %{"file" => "a.ex"}}),
        "bead-2-worker" => WorkOutput.new(%{work_unit_id: "bead-2-worker", status: :success, result: %{"file" => "b.ex"}})
      }
    }

    context = PipelineExecutor.build_context_prompt(state, fan_in_unit)

    # Should see both bead outputs
    assert context =~ "bead-1-worker"
    assert context =~ "bead-2-worker"
    assert context =~ "a.ex"
    assert context =~ "b.ex"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test fan-out child gets"`
Expected: FAIL (build_context_prompt/2 doesn't exist)

**Step 3: Write minimal implementation**

Rewrite `build_context_prompt` to accept unit and dispatch by role:

```elixir
@spec build_context_prompt(map(), WorkUnit.t()) :: String.t()
def build_context_prompt(state, unit) do
  outputs_dir = ".i-love-you-3000/runs/#{state.run_id}/outputs"
  base = """
  [Pipeline context]
  Design document: #{state.design_doc}
  Output directory: #{outputs_dir}
  Write your output to: #{outputs_dir}/#{unit.id}.json
  """

  cond do
    # Fan-out child: gets bead data + chain predecessor
    unit.parent != nil ->
      bead_data = """
      [Bead assignment]
      Bead ID: #{unit.data["bead_id"]}
      Bead title: #{unit.data["bead_title"]}
      Bead description: #{unit.data["bead_description"]}
      """

      chain_outputs = unit.blocked_by
        |> Enum.map(fn dep_id -> {dep_id, Map.get(state.outputs, dep_id)} end)
        |> Enum.reject(fn {_, o} -> is_nil(o) end)
        |> format_outputs("Chain predecessor outputs")

      # Also include pre-fan-out outputs (outputs from units with no parent)
      pre_outputs = state.outputs
        |> Enum.filter(fn {uid, _} ->
          u = Map.get(state.units, uid)
          u && u.parent == nil
        end)
        |> format_outputs("Pre-fan-out outputs")

      base <> pre_outputs <> bead_data <> chain_outputs

    # Fan-in node: blocked by a parent grouping -> collect child outputs
    has_parent_dep?(unit, state.units) ->
      parent_deps = Enum.filter(unit.blocked_by, fn dep_id ->
        dep = Map.get(state.units, dep_id)
        dep && WorkUnit.children(dep_id, state.units) != []
      end)

      collected = Enum.flat_map(parent_deps, fn parent_id ->
        WorkUnit.children(parent_id, state.units)
        |> Enum.map(fn child -> {child.id, Map.get(state.outputs, child.id)} end)
        |> Enum.reject(fn {_, o} -> is_nil(o) end)
      end)

      pre_outputs = state.outputs
        |> Enum.filter(fn {uid, _} ->
          u = Map.get(state.units, uid)
          u && u.parent == nil && uid not in parent_deps
        end)
        |> format_outputs("Previous step outputs")

      base <> pre_outputs <> format_outputs(collected, "Collected outputs from parallel group")

    # Sequential: all prior outputs
    true ->
      all_outputs = state.outputs
        |> Enum.map(fn {uid, output} -> {uid, output} end)
        |> format_outputs("Previous step outputs")

      base <> all_outputs
  end
end

# Keep old arity for backward compat during transition
def build_context_prompt(state) do
  # Used when no specific unit context needed
  build_context_prompt(state, nil)
end
```

Update `spawn_unit` (line 510) to pass `unit` to `build_context_prompt(state, unit)`.

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: implement layered context passing for pipeline units

Fan-out children get bead-specific data + chain predecessor outputs.
Fan-in nodes get collected outputs from all children of their parent deps.
Sequential nodes get all prior outputs."
```

---

## Task 5: Fan-In With Failure Requires Approval

**Why:** Spec Section 6: if any child of the fan-out parent has failed when all children are terminal, the fan-in node enters `requires_approval` with reason "check and address failure." The pipeline pauses until the user approves or retries.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/work_unit.ex` (add `requires_approval` status or field)
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (check on parent completion)
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
describe "fan-in with failure" do
  test "pauses pipeline when parent has failed children and fan-in node is next" do
    # Parent "worker" has 2 children, one failed
    parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
    child1 = WorkUnit.new(%{id: "b1-worker", title: "B1", type: :implement, parent: "worker", data: %{}, status: :completed})
    child1 = %{child1 | status: :completed, completed_at: DateTime.utc_now()}
    child2 = WorkUnit.new(%{id: "b2-worker", title: "B2", type: :implement, parent: "worker", data: %{}, status: :failed})
    child2 = %{child2 | status: :failed, error: "timeout"}

    # Fan-in node blocked by parent
    finish = WorkUnit.new(%{id: "finish", title: "Finish", type: :complete, blocked_by: ["worker"], data: %{}})

    units = %{
      "worker" => parent,
      "b1-worker" => child1,
      "b2-worker" => child2,
      "finish" => finish
    }

    state = build_state(%{
      units: units,
      active: %{}
    })

    {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

    # Pipeline should be paused, not running finish
    assert new_state.status == :paused
    # finish should not have started
    assert new_state.units["finish"].status == :pending
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test pauses pipeline when parent has failed"`
Expected: FAIL

**Step 3: Write minimal implementation**

In `handle_info(:schedule_ready)`, after finding ready units, check if any ready unit is blocked by a completed parent that has failures:

```elixir
# In schedule_ready, after computing ready units:
{ready_with_approval, state} = check_fan_in_approval(ready, state)
# Use ready_with_approval instead of ready for spawning
```

```elixir
defp check_fan_in_approval(ready_units, state) do
  # For each ready unit, check if it's a fan-in node blocked by a parent with failures
  {to_pause, to_run} = Enum.split_with(ready_units, fn unit ->
    Enum.any?(unit.blocked_by, fn dep_id ->
      dep = Map.get(state.units, dep_id)
      if dep do
        children = WorkUnit.children(dep_id, state.units)
        children != [] and
          Enum.all?(children, & &1.status in [:completed, :failed]) and
          Enum.any?(children, & &1.status == :failed)
      else
        false
      end
    end)
  end)

  if to_pause != [] do
    Logger.info("Fan-in paused: parent has failed children. Requires approval.")
    broadcast_state_change(state, {:requires_approval, "check and address failure"})
    {to_run, %{state | status: :paused}}
  else
    {ready_units, state}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: fan-in pauses on partial failure with approval required

When a fan-in node becomes ready but its parent grouping has failed
children, the pipeline pauses with requires_approval status. User
must review and approve (or retry) before the fan-in node executes."
```

---

## Task 6: Image Rebuild as Tree Unit

**Why:** Spec Section 6: image rebuild must be a visible work unit in the tree (not an async Task). A retry clone gets added as child blocked by the rebuild unit. Currently `start_image_rebuild` (line 139) uses `Task.async`.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (replace Task with work units)
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
describe "image rebuild as tree unit" do
  test "creates image-builder and retry units in the tree on missing_tool" do
    unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
    running_unit = WorkUnit.start(unit, "container-abc")
    units = %{"step-1" => running_unit}

    run_id = "test-run-rebuild-tree"
    outputs_dir = Path.join([System.tmp_dir!(), ".i-love-you-3000", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    File.write!(
      Path.join(outputs_dir, "step-1.json"),
      Jason.encode!(%{"error" => "missing_tool", "tool" => "jq", "context" => "parsing"})
    )

    state = build_state(%{
      project_path: Path.join(System.tmp_dir!(), ""),
      run_id: run_id,
      units: units,
      active: %{"container-abc" => "step-1"}
    })

    {:noreply, new_state} =
      PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

    # Should have image-builder and retry units in the tree
    assert Map.has_key?(new_state.units, "image-builder-step-1")
    assert Map.has_key?(new_state.units, "retry-step-1")

    builder = new_state.units["image-builder-step-1"]
    assert builder.type == :implement
    assert builder.blocked_by == []  # Can run immediately

    retry = new_state.units["retry-step-1"]
    assert retry.blocked_by == ["image-builder-step-1"]
    assert retry.data["agent_config"] == "test-agent"  # Same config as failed unit

    # Should NOT have rebuild_task (that's the old approach)
    assert new_state.rebuild_task == nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test creates image-builder"`
Expected: FAIL

**Step 3: Write minimal implementation**

Replace the `start_image_rebuild` call in `handle_unit_completion`'s missing_tool branch with tree unit creation:

```elixir
# In the missing_tool branch of handle_unit_completion, replace start_image_rebuild with:

# Create image-builder unit
builder_id = "image-builder-#{unit_id}"
builder_unit = WorkUnit.new(%{
  id: builder_id,
  title: "Rebuild image for #{unit_id}",
  type: :implement,
  blocked_by: [],
  data: %{
    "agent_config" => "image-builder",
    "tool" => tool,
    "context" => context,
    "rebuild_for" => unit_id
  }
})

# Create retry unit (clone of failed unit, blocked by builder)
retry_id = "retry-#{unit_id}"
retry_unit = WorkUnit.new(%{
  id: retry_id,
  title: "Retry #{unit.title || unit_id}",
  type: unit.type,
  blocked_by: [builder_id],
  data: unit.data
})

units = Map.merge(units, %{builder_id => builder_unit, retry_id => retry_unit})
TreePersistence.save(state.project_path, state.run_id, units)
broadcast_state_change(state, Events.units_added(state.run_id, [builder_id, retry_id]))

new_state = %{state | units: units, active: active, outputs: outputs}
send(self(), :schedule_ready)
{:noreply, new_state}
```

Remove `rebuild_task` and `failed_node` from the struct (or leave them for now and deprecate).

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: image rebuild as visible tree units instead of async Task

On missing_tool detection, creates image-builder and retry work units
in the tree. The retry unit is blocked by the builder. Both are visible
in the UI and participate in normal scheduling."
```

---

## Task 7: Topological UI Ordering

**Why:** Spec Section 5: UI must sort by execution order (topological via `blocked_by`), not alphabetically. Currently `build_tree` at `pipeline_progress.ex:101` and `build_tree_node` at line 110 use `Enum.sort_by(roots, & &1.id)`.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex` (lines 91-113)
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`

**Step 1: Write the failing test**

Add to `pipeline_progress_test.exs`:

```elixir
describe "topological ordering" do
  test "renders units in execution order, not alphabetical" do
    # z-step has no deps (should be first), a-step depends on z-step (should be second)
    units = %{
      "z-step" => %WorkUnit{
        id: "z-step",
        title: "First Step",
        type: :implement,
        data: %{},
        blocked_by: [],
        status: :completed,
        completed_at: DateTime.utc_now()
      },
      "a-step" => %WorkUnit{
        id: "a-step",
        title: "Second Step",
        type: :implement,
        data: %{},
        blocked_by: ["z-step"],
        status: :pending
      }
    }

    html = render_component(PipelineProgress,
      id: "pipeline-progress",
      units: units,
      run_status: :pending
    )

    # z-step should appear before a-step in the HTML
    z_pos = :binary.match(html, "First Step") |> elem(0)
    a_pos = :binary.match(html, "Second Step") |> elem(0)
    assert z_pos < a_pos, "Expected 'First Step' before 'Second Step' but got z_pos=#{z_pos}, a_pos=#{a_pos}"
  end

  test "children within a parent are sorted by execution order" do
    units = %{
      "parent" => %WorkUnit{id: "parent", title: "Group", type: :implement, data: %{}, status: :pending},
      "z-child" => %WorkUnit{id: "z-child", title: "First Child", type: :implement, data: %{}, parent: "parent", blocked_by: ["source"], status: :pending},
      "a-child" => %WorkUnit{id: "a-child", title: "Second Child", type: :implement, data: %{}, parent: "parent", blocked_by: ["z-child"], status: :pending},
      "source" => %WorkUnit{id: "source", title: "Source", type: :implement, data: %{}, status: :completed, completed_at: DateTime.utc_now()}
    }

    html = render_component(PipelineProgress,
      id: "pipeline-progress",
      units: units,
      run_status: :pending
    )

    z_pos = :binary.match(html, "First Child") |> elem(0)
    a_pos = :binary.match(html, "Second Child") |> elem(0)
    assert z_pos < a_pos
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs --trace -t "test renders units in execution order"`
Expected: FAIL (alphabetical sort puts a-step before z-step)

**Step 3: Write minimal implementation**

Replace the `Enum.sort_by` calls in `pipeline_progress.ex` with topological sort:

```elixir
# Replace build_tree function
defp build_tree(units) do
  children_map =
    units
    |> Map.values()
    |> Enum.group_by(& &1.parent)

  roots = Map.get(children_map, nil, [])

  topo_sort(roots, units)
  |> Enum.map(fn unit -> build_tree_node(unit, children_map, units) end)
end

defp build_tree_node(unit, children_map, units) do
  children = Map.get(children_map, unit.id, [])

  child_nodes =
    topo_sort(children, units)
    |> Enum.map(fn child -> build_tree_node(child, children_map, units) end)

  %{unit: unit, children: child_nodes}
end

# Topological sort: units with no (unresolved) blocked_by first
defp topo_sort(units_list, all_units) do
  # Kahn's algorithm over the subset
  ids = MapSet.new(units_list, & &1.id)
  unit_map = Map.new(units_list, & {&1.id, &1})

  # In-degree: count of blocked_by refs that are within this subset
  in_degree = Map.new(units_list, fn u ->
    deg = Enum.count(u.blocked_by, & &1 in ids)
    {u.id, deg}
  end)

  # Build adjacency: if B is blocked_by A, A -> B
  adjacency = Enum.reduce(units_list, %{}, fn u, acc ->
    Enum.reduce(u.blocked_by, acc, fn dep_id, acc2 ->
      if dep_id in ids do
        Map.update(acc2, dep_id, [u.id], &[u.id | &1])
      else
        acc2
      end
    end)
  end)

  do_topo_sort(in_degree, adjacency, unit_map, [])
end

defp do_topo_sort(in_degree, adjacency, unit_map, result) do
  # Find nodes with in-degree 0
  zeroes = in_degree
    |> Enum.filter(fn {_id, deg} -> deg == 0 end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()  # Stable secondary sort by ID

  if zeroes == [] do
    # Add any remaining nodes (cycles or disconnected)
    remaining = Map.keys(in_degree) |> Enum.sort()
    result ++ Enum.map(remaining, &Map.get(unit_map, &1))
  else
    new_result = result ++ Enum.map(zeroes, &Map.get(unit_map, &1))

    # Remove zeroes and reduce in-degrees
    new_in_degree = Map.drop(in_degree, zeroes)

    new_in_degree = Enum.reduce(zeroes, new_in_degree, fn zero_id, acc ->
      neighbors = Map.get(adjacency, zero_id, [])
      Enum.reduce(neighbors, acc, fn n_id, acc2 ->
        if Map.has_key?(acc2, n_id) do
          Map.update!(acc2, n_id, &max(&1 - 1, 0))
        else
          acc2
        end
      end)
    end)

    do_topo_sort(new_in_degree, adjacency, unit_map, new_result)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
git commit -m "feat: topological UI ordering for pipeline progress tree

Replace alphabetical sort with Kahn's algorithm topological sort.
Units with no dependencies appear first. Children within parent
groups follow blocked_by ordering."
```

---

## Task 8: Assessor Agent

**Why:** Spec Section 3: when a bead chain completes with `needs_followup` in output, the executor creates an assessor work unit. If the assessor approves, new child chains are added under the fan-out parent.

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/assessor.ex`
- Test: `apps/orchestrator/test/orchestrator/assessor_test.exs`
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/assessor_test.exs
defmodule Orchestrator.AssessorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{Assessor, WorkUnit, DAG}

  describe "detect_followup_request/1" do
    test "detects needs_followup in output" do
      output = %{
        "result" => "done",
        "needs_followup" => [
          %{"id" => "fix-edge-case", "title" => "Fix edge case in auth"}
        ]
      }

      assert {:followup, items} = Assessor.detect_followup_request(output)
      assert length(items) == 1
    end

    test "returns nil when no followup needed" do
      output = %{"result" => "done"}
      assert nil == Assessor.detect_followup_request(output)
    end

    test "returns nil for empty followup list" do
      output = %{"needs_followup" => []}
      assert nil == Assessor.detect_followup_request(output)
    end
  end

  describe "create_assessor_unit/3" do
    test "creates assessor unit as child of fan-out parent" do
      unit = Assessor.create_assessor_unit("worker", "bead-1-finish", [
        %{"id" => "fix-1", "title" => "Fix edge case"}
      ])

      assert unit.parent == "worker"
      assert unit.type == :assess
      assert unit.blocked_by == ["bead-1-finish"]
      assert unit.data["followup_items"] != nil
    end
  end

  describe "create_followup_chains/4" do
    test "creates new bead chains from assessor output" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %DAG.Node{id: "code-review", name: "Code Review", agent_config: "review-agent"}
        ],
        edges: [
          %DAG.Edge{from: "worker", to: "code-review"},
          %DAG.Edge{from: "code-review", to: nil, fan_in: true}
        ]
      }

      approved_items = [
        %{"id" => "fix-edge", "title" => "Fix edge case"}
      ]

      {new_units, added_ids} = Assessor.create_followup_chains(
        "worker", "assessor-bead-1", dag, approved_items
      )

      assert length(added_ids) == 2  # worker + code-review for one item
      assert Map.has_key?(new_units, "fix-edge-worker")
      assert new_units["fix-edge-worker"].parent == "worker"
      assert new_units["fix-edge-worker"].blocked_by == ["assessor-bead-1"]
      assert Map.has_key?(new_units, "fix-edge-code-review")
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/assessor_test.exs --trace`
Expected: FAIL (module not available)

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/assessor.ex
defmodule Orchestrator.Assessor do
  @moduledoc """
  Handles assessor agent logic for dynamic work creation.

  When a bead chain completes with needs_followup in its output,
  the assessor evaluates and optionally creates new child chains.
  One level only: assessor-created children cannot request followup.
  """

  alias Orchestrator.{WorkUnit, DAG}

  @doc "Detects if output contains a followup work request."
  @spec detect_followup_request(map()) :: {:followup, [map()]} | nil
  def detect_followup_request(%{"needs_followup" => items}) when is_list(items) and items != [] do
    {:followup, items}
  end
  def detect_followup_request(_), do: nil

  @doc "Creates an assessor work unit as child of the fan-out parent."
  @spec create_assessor_unit(String.t(), String.t(), [map()]) :: WorkUnit.t()
  def create_assessor_unit(parent_id, requesting_unit_id, followup_items) do
    WorkUnit.new(%{
      id: "assessor-#{requesting_unit_id}",
      title: "Assess followup from #{requesting_unit_id}",
      type: :assess,
      parent: parent_id,
      blocked_by: [requesting_unit_id],
      data: %{
        "agent_config" => "assessor",
        "followup_items" => followup_items,
        "requesting_unit" => requesting_unit_id
      }
    })
  end

  @doc "Creates new bead chains from assessor-approved items."
  @spec create_followup_chains(String.t(), String.t(), DAG.t(), [map()]) :: {map(), [String.t()]}
  def create_followup_chains(parent_id, assessor_id, dag, approved_items) do
    # Find chain nodes between fan-out entry and fan-in
    chain_node_ids = find_chain_nodes(dag, parent_id)
    node_configs = Map.new(dag.nodes, & {&1.id, &1})

    Enum.reduce(approved_items, {%{}, []}, fn item, {units_acc, ids_acc} ->
      item_id = item["id"]

      {chain_units, chain_ids} =
        chain_node_ids
        |> Enum.with_index()
        |> Enum.map(fn {node_id, idx} ->
          child_id = "#{item_id}-#{node_id}"
          dag_node = Map.get(node_configs, node_id)

          blocked_by =
            if idx == 0 do
              [assessor_id]
            else
              prev_node_id = Enum.at(chain_node_ids, idx - 1)
              ["#{item_id}-#{prev_node_id}"]
            end

          unit = WorkUnit.new(%{
            id: child_id,
            title: "#{item["title"]} - #{dag_node && dag_node.name || node_id}",
            type: :implement,
            parent: parent_id,
            blocked_by: blocked_by,
            data: %{
              "agent_config" => dag_node && dag_node.agent_config,
              "bead_id" => item_id,
              "bead_title" => item["title"],
              "chain_node" => node_id,
              "from_assessor" => true
            }
          })

          {child_id, unit}
        end)
        |> Enum.unzip()

      new_map = Map.new(Enum.zip(chain_ids, chain_units))
      {Map.merge(units_acc, new_map), ids_acc ++ chain_ids}
    end)
  end

  defp find_chain_nodes(dag, entry_id) do
    edge_map = Map.new(dag.edges, & {&1.from, &1})
    do_find_chain(entry_id, edge_map, [])
  end

  defp do_find_chain(node_id, edge_map, acc) do
    acc = acc ++ [node_id]
    case Map.get(edge_map, node_id) do
      %{fan_in: true} -> acc
      %{to: nil} -> acc
      %{to: next_id} -> do_find_chain(next_id, edge_map, acc)
      nil -> acc
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/assessor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/assessor.ex apps/orchestrator/test/orchestrator/assessor_test.exs
git commit -m "feat: add Assessor module for dynamic work creation

Detects needs_followup in completed unit output, creates assessor
units, and generates followup bead chains. One level only: assessor-
created children cannot request further followup."
```

---

## Task 9: Wire Assessor into Executor

**Why:** The Assessor module exists but the executor doesn't call it. After a fan-out child completes, the executor must check for followup requests and create assessor units.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
describe "assessor integration" do
  test "creates assessor unit when completed child has needs_followup" do
    parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
    child = WorkUnit.new(%{id: "bead-1-worker", title: "B1", type: :implement, parent: "worker", data: %{"from_assessor" => false}})
    child = WorkUnit.start(child, "container-abc")

    units = %{"worker" => parent, "bead-1-worker" => child}

    run_id = "test-run-assessor"
    project_path = System.tmp_dir!() |> Path.join("assessor_test_#{System.unique_integer([:positive])}")
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    # Write output with followup request
    File.write!(
      Path.join(outputs_dir, "bead-1-worker.json"),
      Jason.encode!(%{
        "result" => "done",
        "needs_followup" => [
          %{"id" => "fix-edge", "title" => "Fix edge case"}
        ]
      })
    )

    dag = %DAG{
      nodes: [%DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"}],
      edges: [%DAG.Edge{from: "worker", to: nil, fan_in: true}]
    }

    state = build_state(%{
      project_path: project_path,
      run_id: run_id,
      units: units,
      active: %{"container-abc" => "bead-1-worker"},
      dag: dag
    })

    {:noreply, new_state} =
      PipelineExecutor.test_handle_unit_completion(state, "container-abc", "bead-1-worker", :success)

    # Should have created an assessor unit
    assert Map.has_key?(new_state.units, "assessor-bead-1-worker")
    assessor = new_state.units["assessor-bead-1-worker"]
    assert assessor.parent == "worker"
    assert assessor.type == :assess

    File.rm_rf!(project_path)
  end

  test "does NOT create assessor for assessor-created children" do
    parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
    child = WorkUnit.new(%{
      id: "fix-edge-worker",
      title: "Fix edge",
      type: :implement,
      parent: "worker",
      data: %{"from_assessor" => true}
    })
    child = WorkUnit.start(child, "container-xyz")

    units = %{"worker" => parent, "fix-edge-worker" => child}

    run_id = "test-run-no-recurse"
    project_path = System.tmp_dir!() |> Path.join("no_recurse_#{System.unique_integer([:positive])}")
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    File.write!(
      Path.join(outputs_dir, "fix-edge-worker.json"),
      Jason.encode!(%{
        "result" => "done",
        "needs_followup" => [%{"id" => "another", "title" => "Another thing"}]
      })
    )

    state = build_state(%{
      project_path: project_path,
      run_id: run_id,
      units: units,
      active: %{"container-xyz" => "fix-edge-worker"}
    })

    {:noreply, new_state} =
      PipelineExecutor.test_handle_unit_completion(state, "container-xyz", "fix-edge-worker", :success)

    # Should NOT have created assessor (one level only)
    refute Map.has_key?(new_state.units, "assessor-fix-edge-worker")

    File.rm_rf!(project_path)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test creates assessor"`
Expected: FAIL

**Step 3: Write minimal implementation**

In `handle_unit_completion` success branch, after creating WorkOutput but before schedule_ready:

```elixir
# Check for assessor trigger (only for fan-out children that aren't from assessor)
state = maybe_create_assessor(new_state, unit_id)
```

```elixir
defp maybe_create_assessor(state, unit_id) do
  unit = Map.get(state.units, unit_id)
  output = Map.get(state.outputs, unit_id)

  # Only for children of a parent (fan-out children), not from assessor
  if unit && unit.parent && output && output.result &&
     unit.data["from_assessor"] != true do
    case Orchestrator.Assessor.detect_followup_request(output.result) do
      {:followup, items} ->
        assessor_unit = Orchestrator.Assessor.create_assessor_unit(
          unit.parent, unit_id, items
        )
        units = Map.put(state.units, assessor_unit.id, assessor_unit)
        TreePersistence.save(state.project_path, state.run_id, units)
        broadcast_state_change(state, Events.units_added(state.run_id, [assessor_unit.id]))
        %{state | units: units}

      nil ->
        state
    end
  else
    state
  end
end
```

Also wire assessor completion: when an assessor unit completes, read its output for approved items and create followup chains. Add `maybe_expand_assessor_output/2`:

```elixir
defp maybe_expand_assessor_output(state, unit_id) do
  unit = Map.get(state.units, unit_id)
  output = Map.get(state.outputs, unit_id)

  if unit && unit.type == :assess && output && output.result do
    approved = output.result["approved_items"] || []
    if approved != [] && state.dag do
      {new_units, added_ids} = Orchestrator.Assessor.create_followup_chains(
        unit.parent, unit_id, state.dag, approved
      )
      units = Map.merge(state.units, new_units)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
      %{state | units: units}
    else
      state
    end
  else
    state
  end
end
```

Call both in the success branch after WorkOutput creation.

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: wire assessor into executor completion handler

On fan-out child completion, checks for needs_followup in output.
Creates assessor unit if found. On assessor completion, creates
followup bead chains. One level only: assessor-created children
are marked from_assessor and cannot trigger further assessors."
```

---

## Task 10: Completed Parent Status Bubbling

**Why:** Spec Section 5: parent nodes must mark completed when all children finish. Currently `completed_parents` is detected but the parent unit itself isn't updated to `:completed` status in the tree.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` (update parent status)
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
describe "parent status bubbling" do
  test "marks parent as completed when all children complete" do
    parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
    child1 = WorkUnit.new(%{id: "b1", title: "B1", type: :implement, parent: "worker", data: %{}, status: :completed})
    child1 = %{child1 | completed_at: DateTime.utc_now()}
    child2 = WorkUnit.new(%{id: "b2", title: "B2", type: :implement, parent: "worker", data: %{}})
    child2 = WorkUnit.start(child2, "container-b2")

    units = %{"worker" => parent, "b1" => child1, "b2" => child2}

    run_id = "test-parent-bubble"
    project_path = System.tmp_dir!() |> Path.join("bubble_#{System.unique_integer([:positive])}")
    outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id, "outputs"])
    File.mkdir_p!(outputs_dir)

    File.write!(Path.join(outputs_dir, "b2.json"), Jason.encode!(%{"result" => "ok"}))

    state = build_state(%{
      project_path: project_path,
      run_id: run_id,
      units: units,
      active: %{"container-b2" => "b2"}
    })

    {:noreply, new_state} =
      PipelineExecutor.test_handle_unit_completion(state, "container-b2", "b2", :success)

    # Parent should be marked as completed
    assert new_state.units["worker"].status == :completed

    File.rm_rf!(project_path)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace -t "test marks parent as completed"`
Expected: FAIL

**Step 3: Write minimal implementation**

In `handle_unit_completion` success branch, after the `completed_parents` check (line 601-604), update parent units:

```elixir
# After detecting completed_parents:
units = Enum.reduce(completed_parents, new_state.units, fn parent_id, units_acc ->
  parent = Map.get(units_acc, parent_id)
  if parent && parent.status != :completed do
    children = WorkUnit.children(parent_id, units_acc)
    any_failed = Enum.any?(children, & &1.status == :failed)
    updated = if any_failed do
      %{parent | status: :failed, error: "children failed"}
    else
      %{parent | status: :completed, completed_at: DateTime.utc_now()}
    end
    Map.put(units_acc, parent_id, updated)
  else
    units_acc
  end
end)

new_state = %{new_state | units: units}
TreePersistence.save(state.project_path, state.run_id, units)
```

**Step 4: Run test to verify it passes**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: bubble parent status when all children reach terminal state

When all children of a parent grouping complete, marks the parent
as completed (or failed if any children failed). This unblocks
fan-in nodes that are blocked_by the parent."
```

---

## Task 11: Run All Tests, Fix Regressions

**Why:** All the above changes may have broken existing tests. This task ensures everything still works together.

**Files:**
- All test files

**Step 1: Run the full test suite**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test --trace`
Expected: All tests pass

**Step 2: Fix any failures**

Address each failure individually, ensuring the fix doesn't violate the spec.

**Step 3: Commit**

```bash
git add -A
git commit -m "test: fix regressions from pipeline behavior implementation"
```

---

## Summary

| Task | What | Key Files |
|------|------|-----------|
| 1 | Fan-out expansion module | `fan_out.ex`, `fan_out_test.exs` |
| 2 | Wire fan-out into executor | `pipeline_executor.ex` |
| 3 | Max concurrency per group | `work_tree.ex`, `pipeline_executor.ex` |
| 4 | Layered context passing | `pipeline_executor.ex` |
| 5 | Fan-in with failure approval | `pipeline_executor.ex` |
| 6 | Image rebuild as tree units | `pipeline_executor.ex` |
| 7 | Topological UI ordering | `pipeline_progress.ex` |
| 8 | Assessor module | `assessor.ex`, `assessor_test.exs` |
| 9 | Wire assessor into executor | `pipeline_executor.ex` |
| 10 | Parent status bubbling | `pipeline_executor.ex` |
| 11 | Full regression test pass | All test files |
