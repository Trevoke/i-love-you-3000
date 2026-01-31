# Skill-Driven Pipeline Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Restructure the default pipeline so each fan-out branch follows the superpowers skill workflow with 5 dedicated nodes, and add chain restart on merge conflict.

**Architecture:** Replace the current 2-node fan-out chain (worker → code-review) with a 5-node chain (setup-worktree → implement → code-review → finish-branch → cleanup-worktree). Add a chain restart detector in the executor that follows the same pattern as image builder recovery.

**Tech Stack:** Elixir/OTP, existing pipeline executor, WorkUnit, FanOut, seed configs (JSON)

---

### Task 1: Add `:skipped` status to WorkUnit

WorkUnit currently supports `pending | running | completed | failed`. We need `:skipped` for units bypassed during chain restart (e.g., cleanup-worktree when finish-branch already cleaned up and triggered restart).

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/work_unit.ex`
- Test: `apps/orchestrator/test/orchestrator/work_unit_test.exs` (create if needed)

**Step 1: Write the failing test**

```elixir
# test/orchestrator/work_unit_test.exs
describe "skip/1" do
  test "marks a pending unit as skipped" do
    unit = WorkUnit.new(%{id: "u1", type: :implement, data: %{}})
    skipped = WorkUnit.skip(unit)
    assert skipped.status == :skipped
  end
end

describe "ready?/2 with skipped dependencies" do
  test "treats skipped deps as satisfied" do
    dep = %{WorkUnit.new(%{id: "dep", type: :implement, data: %{}}) | status: :skipped}
    unit = WorkUnit.new(%{id: "u1", type: :implement, data: %{}, blocked_by: ["dep"]})
    units = %{"dep" => dep, "u1" => unit}
    assert WorkUnit.ready?(unit, units)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs --seed 0`
Expected: FAIL — `skip/1` undefined, `:skipped` not handled

**Step 3: Implement**

In `work_unit.ex`:
- Add `:skipped` to the `@type status` union: `:pending | :running | :completed | :failed | :skipped`
- Add `skip/1` function:
  ```elixir
  @spec skip(t()) :: t()
  def skip(%__MODULE__{status: :pending} = unit) do
    %{unit | status: :skipped}
  end
  ```
- Update `ready?/2` — skipped deps count as satisfied:
  ```elixir
  # In the Enum.all? inside ready?/2:
  %__MODULE__{status: status} when status in [:completed, :skipped] -> true
  ```
- Update `parent_complete?/2` — skipped children count as terminal:
  ```elixir
  Enum.all?(kids, fn child -> child.status in [:completed, :failed, :skipped] end)
  ```
- Add `parse_status("skipped"), do: :skipped`

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/work_unit_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/work_unit.ex apps/orchestrator/test/orchestrator/work_unit_test.exs
git commit -m "feat: add :skipped status to WorkUnit for chain restart bypass"
```

---

### Task 2: Replace seed DAG with 5-node fan-out chain

**Files:**
- Modify: `apps/orchestrator_web/priv/seed_dag.json`
- Test: `apps/orchestrator_web/test/orchestrator_web/seeder_test.exs` (update existing)

**Step 1: Write the failing test**

Add a test that loads the seed DAG and verifies the new structure:

```elixir
test "seed DAG has 5-node fan-out chain" do
  dag_path = Application.app_dir(:orchestrator_web, "priv/seed_dag.json")
  {:ok, content} = File.read(dag_path)
  {:ok, dag_data} = Jason.decode(content)

  node_ids = Enum.map(dag_data["nodes"], & &1["id"])
  assert "setup-worktree" in node_ids
  assert "implement" in node_ids
  assert "code-review" in node_ids
  assert "finish-branch" in node_ids
  assert "cleanup-worktree" in node_ids
  assert "pipeline-complete" in node_ids
  refute "worker" in node_ids
  refute "finish-dev" in node_ids

  # Verify fan-out/fan-in edges
  edges = dag_data["edges"]
  fan_out_edge = Enum.find(edges, & &1["fan_out"])
  assert fan_out_edge["from"] == "create-beads"
  assert fan_out_edge["to"] == "setup-worktree"

  fan_in_edge = Enum.find(edges, & &1["fan_in"])
  assert fan_in_edge["from"] == "cleanup-worktree"
  assert fan_in_edge["to"] == "pipeline-complete"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: FAIL — "worker" still in node_ids, "setup-worktree" not found

**Step 3: Rewrite seed_dag.json**

Replace contents of `apps/orchestrator_web/priv/seed_dag.json` with:

```json
{
  "_comment": "Pipeline starts at write-plan. Brainstorming happens with lead agent before pipeline.",
  "nodes": [
    {"id": "write-plan", "agent_config": "write-plan", "name": "Write Implementation Plan", "description": "Create detailed implementation plan from design"},
    {"id": "prep-image", "agent_config": "prep-image", "name": "Prepare Project Image", "description": "Analyze plan and create project-specific Dockerfile"},
    {"id": "create-beads", "agent_config": "create-beads", "name": "Create Beads", "description": "Break plan into parallelizable bead units"},
    {"id": "setup-worktree", "agent_config": "setup-worktree", "name": "Setup Worktree", "description": "Create isolated git worktree for parallel development"},
    {"id": "implement", "agent_config": "implement", "name": "Implement (TDD)", "description": "Implement bead task using test-driven development"},
    {"id": "code-review", "agent_config": "code-review", "name": "Code Review", "description": "Review implementation and fix issues via TDD"},
    {"id": "finish-branch", "agent_config": "finish-branch", "name": "Finish Branch", "description": "Merge worktree branch back to core branch"},
    {"id": "cleanup-worktree", "agent_config": "cleanup-worktree", "name": "Cleanup Worktree", "description": "Remove worktree after successful merge"},
    {"id": "pipeline-complete", "name": "Pipeline Complete", "description": "All branches merged successfully"}
  ],
  "edges": [
    {"from": "write-plan", "to": "prep-image"},
    {"from": "prep-image", "to": "create-beads"},
    {"from": "create-beads", "to": "setup-worktree", "fan_out": true},
    {"from": "setup-worktree", "to": "implement"},
    {"from": "implement", "to": "code-review"},
    {"from": "code-review", "to": "finish-branch"},
    {"from": "finish-branch", "to": "cleanup-worktree"},
    {"from": "cleanup-worktree", "to": "pipeline-complete", "fan_in": true}
  ]
}
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/priv/seed_dag.json apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
git commit -m "feat: replace seed DAG with 5-node skill-driven fan-out chain"
```

---

### Task 3: Replace seed agent configs

Remove old agent configs (worker, finish-dev) and add new ones (setup-worktree, implement, finish-branch, cleanup-worktree). Update code-review with TDD skill.

**Files:**
- Remove: `apps/orchestrator_web/priv/seed_agents/worker.json`
- Remove: `apps/orchestrator_web/priv/seed_agents/finish-dev.json`
- Create: `apps/orchestrator_web/priv/seed_agents/setup-worktree.json`
- Create: `apps/orchestrator_web/priv/seed_agents/implement.json`
- Create: `apps/orchestrator_web/priv/seed_agents/finish-branch.json`
- Create: `apps/orchestrator_web/priv/seed_agents/cleanup-worktree.json`
- Modify: `apps/orchestrator_web/priv/seed_agents/code-review.json`
- Test: `apps/orchestrator_web/test/orchestrator_web/seeder_test.exs`

**Step 1: Write the failing test**

```elixir
test "seed agents include skill-driven pipeline agents" do
  agents_path = Application.app_dir(:orchestrator_web, "priv/seed_agents")
  files = File.ls!(agents_path) |> Enum.sort()

  assert "setup-worktree.json" in files
  assert "implement.json" in files
  assert "finish-branch.json" in files
  assert "cleanup-worktree.json" in files
  refute "worker.json" in files
  refute "finish-dev.json" in files

  # Verify code-review has TDD skill
  {:ok, cr} = File.read(Path.join(agents_path, "code-review.json"))
  {:ok, cr_data} = Jason.decode(cr)
  assert "test-driven-development" in cr_data["skills"]
  assert "requesting-code-review" in cr_data["skills"]
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: FAIL — worker.json still exists, setup-worktree.json missing

**Step 3: Create and modify files**

Delete `worker.json` and `finish-dev.json`.

Create `setup-worktree.json`:
```json
{
  "name": "setup-worktree",
  "type": "worker",
  "skills": ["using-git-worktrees"],
  "requires_approval": false,
  "system_prompt": "You set up isolated workspaces for parallel development.\n\nWhen invoked:\n1. Read the bead context from the pipeline context above\n2. Use the using-git-worktrees skill to create a worktree branching from the core branch\n3. Name the branch after the bead ID\n4. Write output: {\"worktree_path\": \"<absolute-path>\", \"branch_name\": \"<branch-name>\"}"
}
```

Create `implement.json`:
```json
{
  "name": "implement",
  "type": "worker",
  "skills": ["test-driven-development"],
  "requires_approval": false,
  "system_prompt": "You implement work units using test-driven development.\n\nWhen invoked:\n1. Read the bead details and worktree path from the pipeline context above\n2. cd into the worktree\n3. Use the test-driven-development skill: write failing test, make it pass, refactor\n4. Commit your work to the worktree branch\n5. Write output: {\"summary\": \"...\", \"files_changed\": [...], \"tests_added\": [...]}\n\nIf you encounter missing tools, write to the output file:\n  {\"error\": \"missing_tool\", \"tool\": \"<tool-name>\", \"context\": \"<why needed>\"}\nThen exit - the pipeline will handle image rebuild."
}
```

Update `code-review.json`:
```json
{
  "name": "code-review",
  "type": "worker",
  "skills": ["requesting-code-review", "test-driven-development"],
  "requires_approval": false,
  "system_prompt": "You review implementations and fix issues you find.\n\nWhen invoked:\n1. Read the worktree path and implementation summary from the pipeline context above\n2. cd into the worktree\n3. Review the diff against the base branch\n4. If issues found: use test-driven-development to fix them, commit fixes\n5. Write output: {\"review_passed\": true, \"issues_found\": [...], \"issues_fixed\": [...]}"
}
```

Create `finish-branch.json`:
```json
{
  "name": "finish-branch",
  "type": "worker",
  "skills": ["finishing-a-development-branch"],
  "requires_approval": false,
  "on_failure_prompt": "The merge failed. Evaluate the error:\n- If the conflict is simple (few lines, clear resolution), attempt to resolve it\n- If the conflict is complex or you're unsure, clean up the worktree and signal restart\nWrite output: {\"merged\": false, \"restart\": true} to trigger a fresh attempt from a new worktree.",
  "system_prompt": "You merge completed work back into the core branch.\n\nWhen invoked:\n1. Read the worktree path and branch name from the pipeline context above\n2. Attempt to merge the branch into the core branch\n3. If merge succeeds: write output {\"merged\": true}\n4. If conflict:\n   a. Assess difficulty (how many files, how complex)\n   b. If easy: resolve the conflict, commit, write {\"merged\": true, \"conflict_resolved\": true}\n   c. If hard or resolution fails: clean up the worktree, write {\"merged\": false, \"restart\": true}"
}
```

Create `cleanup-worktree.json`:
```json
{
  "name": "cleanup-worktree",
  "type": "worker",
  "skills": ["using-git-worktrees"],
  "requires_approval": false,
  "system_prompt": "You clean up worktrees after work is complete.\n\nWhen invoked:\n1. Read the worktree path from the pipeline context above\n2. Remove the worktree with git worktree remove\n3. Delete the branch if it was merged\n4. Write output: {\"cleaned\": true}"
}
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/
git add apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
git commit -m "feat: replace seed agent configs for skill-driven pipeline"
```

---

### Task 4: Add seed skills for fan-out agents

The agents reference skills by name. Skill directories with `SKILL.md` files need to exist. Add them as seed skills so they're copied to new projects.

**Files:**
- Create: `apps/orchestrator_web/priv/seed_skills/using-git-worktrees/SKILL.md`
- Create: `apps/orchestrator_web/priv/seed_skills/test-driven-development/SKILL.md`
- Create: `apps/orchestrator_web/priv/seed_skills/requesting-code-review/SKILL.md`
- Create: `apps/orchestrator_web/priv/seed_skills/finishing-a-development-branch/SKILL.md`

**Step 1: Write the failing test**

```elixir
test "seed skills include fan-out agent skills" do
  skills_path = Application.app_dir(:orchestrator_web, "priv/seed_skills")
  dirs = File.ls!(skills_path) |> Enum.sort()

  for skill <- ["using-git-worktrees", "test-driven-development",
                "requesting-code-review", "finishing-a-development-branch"] do
    assert skill in dirs, "Missing seed skill: #{skill}"
    skill_md = Path.join([skills_path, skill, "SKILL.md"])
    assert File.exists?(skill_md), "Missing SKILL.md for #{skill}"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: FAIL — skill directories don't exist

**Step 3: Create skill directories**

For each skill, create a directory under `apps/orchestrator_web/priv/seed_skills/` with a `SKILL.md` file. The content of each `SKILL.md` should be the corresponding superpowers skill content. Source each from:

- `~/.claude/plugins/cache/superpowers-marketplace/superpowers/4.1.1/skills/using-git-worktrees/using-git-worktrees.md`
- `~/.claude/plugins/cache/superpowers-marketplace/superpowers/4.1.1/skills/test-driven-development/test-driven-development.md`
- `~/.claude/plugins/cache/superpowers-marketplace/superpowers/4.1.1/skills/requesting-code-review/requesting-code-review.md`
- `~/.claude/plugins/cache/superpowers-marketplace/superpowers/4.1.1/skills/finishing-a-development-branch/finishing-a-development-branch.md`

Copy each file's content into the corresponding `SKILL.md`. These are the skills themselves — Claude Code in the sandbox reads them the same way it does locally.

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/priv/seed_skills/
git add apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
git commit -m "feat: add seed skills for skill-driven pipeline agents"
```

---

### Task 5: Verify fan-out handles 5-node chains

The existing `FanOut.expand/4` uses recursive `collect_chain/3` which should already handle arbitrary chain lengths. This task verifies that with a test.

**Files:**
- Test: `apps/orchestrator/test/orchestrator/fan_out_test.exs`

**Step 1: Write the test**

```elixir
describe "expand/4 with 5-node chain" do
  test "creates per-bead chains with 5 nodes each" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "source", name: "Source", produces_work: true},
        %DAG.Node{id: "setup-worktree", name: "Setup Worktree", agent_config: "setup-worktree"},
        %DAG.Node{id: "implement", name: "Implement", agent_config: "implement"},
        %DAG.Node{id: "code-review", name: "Code Review", agent_config: "code-review"},
        %DAG.Node{id: "finish-branch", name: "Finish Branch", agent_config: "finish-branch"},
        %DAG.Node{id: "cleanup-worktree", name: "Cleanup", agent_config: "cleanup-worktree"},
        %DAG.Node{id: "done", name: "Done"}
      ],
      edges: [
        %DAG.Edge{from: "source", to: "setup-worktree", fan_out: true},
        %DAG.Edge{from: "setup-worktree", to: "implement"},
        %DAG.Edge{from: "implement", to: "code-review"},
        %DAG.Edge{from: "code-review", to: "finish-branch"},
        %DAG.Edge{from: "finish-branch", to: "cleanup-worktree"},
        %DAG.Edge{from: "cleanup-worktree", to: "done", fan_in: true}
      ]
    }

    # Build initial units from DAG
    units = build_initial_units(dag)
    source = %{units["source"] | status: :completed}
    units = Map.put(units, "source", source)

    beads = [
      %{"id" => "bead-1", "title" => "Auth", "description" => "Add auth"},
      %{"id" => "bead-2", "title" => "API", "description" => "Add API"}
    ]

    {:ok, updated, added_ids} = FanOut.expand(units, dag, "source", beads)

    # 5 nodes per bead × 2 beads = 10 child units
    assert length(added_ids) == 10

    # Verify chain order for bead-1
    b1_setup = updated["bead-1-setup-worktree"]
    b1_impl = updated["bead-1-implement"]
    b1_review = updated["bead-1-code-review"]
    b1_finish = updated["bead-1-finish-branch"]
    b1_cleanup = updated["bead-1-cleanup-worktree"]

    assert b1_setup.blocked_by == ["source"]
    assert b1_impl.blocked_by == ["bead-1-setup-worktree"]
    assert b1_review.blocked_by == ["bead-1-implement"]
    assert b1_finish.blocked_by == ["bead-1-code-review"]
    assert b1_cleanup.blocked_by == ["bead-1-finish-branch"]

    # All parented to entry node
    assert b1_setup.parent == "setup-worktree"
    assert b1_cleanup.parent == "setup-worktree"

    # Fan-in target rewired to entry node
    assert updated["done"].blocked_by == ["setup-worktree"]
  end
end
```

**Step 2: Run test**

Run: `mix test apps/orchestrator/test/orchestrator/fan_out_test.exs --seed 0`
Expected: PASS (existing code handles this). If it fails, investigate and fix.

**Step 3: Commit**

```bash
git add apps/orchestrator/test/orchestrator/fan_out_test.exs
git commit -m "test: verify fan-out handles 5-node chains"
```

---

### Task 6: Implement chain restart detector

When a finish-branch unit completes with `{"restart": true}`, create a new 5-unit chain for the same bead and skip the original cleanup-worktree.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Create: `apps/orchestrator/lib/orchestrator/chain_restart.ex`
- Test: `apps/orchestrator/test/orchestrator/chain_restart_test.exs`

**Step 1: Write the failing test for ChainRestart module**

```elixir
# test/orchestrator/chain_restart_test.exs
defmodule Orchestrator.ChainRestartTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{ChainRestart, WorkUnit, DAG}

  describe "maybe_restart/4" do
    test "returns :no_restart when output has no restart signal" do
      output = %{"merged" => true}
      assert :no_restart = ChainRestart.maybe_restart(output, "bead-1-finish-branch", %{}, dag())
    end

    test "creates 5-unit restart chain when restart: true" do
      output = %{"merged" => false, "restart" => true}
      units = build_completed_chain("bead-1")

      {:restart, new_units, added_ids, skip_id} =
        ChainRestart.maybe_restart(output, "bead-1-finish-branch", units, dag())

      assert length(added_ids) == 5
      assert "bead-1-r1-setup-worktree" in added_ids
      assert "bead-1-r1-implement" in added_ids
      assert "bead-1-r1-code-review" in added_ids
      assert "bead-1-r1-finish-branch" in added_ids
      assert "bead-1-r1-cleanup-worktree" in added_ids

      # First unit blocked by the completed finish-branch
      r1_setup = new_units["bead-1-r1-setup-worktree"]
      assert r1_setup.blocked_by == ["bead-1-finish-branch"]

      # Chain is sequential
      r1_impl = new_units["bead-1-r1-implement"]
      assert r1_impl.blocked_by == ["bead-1-r1-setup-worktree"]

      # Skip ID points to original cleanup
      assert skip_id == "bead-1-cleanup-worktree"
    end

    test "increments restart counter (r1, r2, r3)" do
      output = %{"merged" => false, "restart" => true}
      units = build_completed_chain("bead-1")

      # First restart
      {:restart, r1_units, _, _} =
        ChainRestart.maybe_restart(output, "bead-1-finish-branch", units, dag())

      # Merge r1 units, mark r1-finish-branch as completed
      merged = Map.merge(units, r1_units)
      merged = put_in(merged["bead-1-r1-finish-branch"].status, :completed)

      # Second restart
      {:restart, r2_units, r2_ids, _} =
        ChainRestart.maybe_restart(output, "bead-1-r1-finish-branch", merged, dag())

      assert "bead-1-r2-setup-worktree" in r2_ids
    end

    test "returns :max_restarts_exceeded after limit" do
      output = %{"merged" => false, "restart" => true}
      # Build state that already has r1, r2, r3 chains
      units = build_chain_with_restarts("bead-1", 3)

      assert :max_restarts_exceeded =
        ChainRestart.maybe_restart(output, "bead-1-r3-finish-branch", units, dag(), max_restarts: 3)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/chain_restart_test.exs --seed 0`
Expected: FAIL — ChainRestart module doesn't exist

**Step 3: Implement ChainRestart module**

Create `apps/orchestrator/lib/orchestrator/chain_restart.ex`:

```elixir
defmodule Orchestrator.ChainRestart do
  @moduledoc """
  Detects merge-failure restart signals and creates new fan-out chains.

  When a finish-branch unit completes with `{"restart": true}`, this module
  creates a fresh 5-unit chain for the same bead. Follows the same dynamic
  work creation pattern as image builder recovery.
  """

  alias Orchestrator.{DAG, WorkUnit}

  @default_max_restarts 3

  @chain_node_ids ~w(setup-worktree implement code-review finish-branch cleanup-worktree)

  @doc """
  Check if a completed unit's output signals a chain restart.

  Returns:
    - `:no_restart` if no restart needed
    - `{:restart, new_units_map, added_ids, skip_id}` with the new chain
    - `:max_restarts_exceeded` if restart limit reached
  """
  def maybe_restart(output, completed_unit_id, units, dag, opts \\ []) do
    max = Keyword.get(opts, :max_restarts, @default_max_restarts)

    if restart_requested?(output) and finish_branch_unit?(completed_unit_id) do
      restart_count = count_restarts(completed_unit_id, units)

      if restart_count >= max do
        :max_restarts_exceeded
      else
        build_restart_chain(completed_unit_id, units, dag, restart_count + 1)
      end
    else
      :no_restart
    end
  end

  defp restart_requested?(%{"restart" => true}), do: true
  defp restart_requested?(_), do: false

  defp finish_branch_unit?(id), do: String.contains?(id, "finish-branch")

  # Count existing restart rounds by looking for r1-, r2-, etc. prefixed units
  defp count_restarts(unit_id, units) do
    # Extract bead prefix: "bead-1-r2-finish-branch" -> "bead-1"
    bead_prefix = extract_bead_prefix(unit_id)

    units
    |> Map.keys()
    |> Enum.count(fn id ->
      String.starts_with?(id, bead_prefix <> "-r") and String.contains?(id, "-setup-worktree")
    end)
  end

  defp extract_bead_prefix(unit_id) do
    # Remove -rN-node-name or -node-name suffix to get bead prefix
    unit_id
    |> String.replace(~r/-r\d+-[^-].*$/, "")
    |> String.replace(~r/-(?:setup-worktree|implement|code-review|finish-branch|cleanup-worktree)$/, "")
  end

  defp build_restart_chain(completed_unit_id, units, _dag, restart_num) do
    bead_prefix = extract_bead_prefix(completed_unit_id)
    round_prefix = "#{bead_prefix}-r#{restart_num}"

    # Get bead data from the completed unit
    completed_unit = Map.get(units, completed_unit_id)
    bead_data = Map.take(completed_unit.data, ["bead_id", "bead_title", "bead_description"])
    parent = completed_unit.parent

    # Build 5-unit chain
    {new_units, added_ids} =
      @chain_node_ids
      |> Enum.with_index()
      |> Enum.reduce({%{}, []}, fn {node_id, index}, {units_acc, ids_acc} ->
        child_id = "#{round_prefix}-#{node_id}"

        blocked_by =
          if index == 0 do
            [completed_unit_id]
          else
            prev = Enum.at(@chain_node_ids, index - 1)
            ["#{round_prefix}-#{prev}"]
          end

        unit = WorkUnit.new(%{
          id: child_id,
          title: "#{node_id} (retry #{restart_num})",
          type: :implement,
          parent: parent,
          blocked_by: blocked_by,
          data: Map.merge(bead_data, %{"agent_config" => node_id, "restart_round" => restart_num})
        })

        {Map.put(units_acc, child_id, unit), ids_acc ++ [child_id]}
      end)

    # Identify the original cleanup-worktree to skip
    skip_id = find_sibling_cleanup(completed_unit_id, units)

    {:restart, new_units, added_ids, skip_id}
  end

  # Find the cleanup-worktree unit in the same chain as the finish-branch
  defp find_sibling_cleanup(finish_branch_id, units) do
    # Replace "finish-branch" with "cleanup-worktree" in the ID
    String.replace(finish_branch_id, "finish-branch", "cleanup-worktree")
    |> then(fn id -> if Map.has_key?(units, id), do: id, else: nil end)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/chain_restart_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/chain_restart.ex apps/orchestrator/test/orchestrator/chain_restart_test.exs
git commit -m "feat: add ChainRestart module for merge-failure recovery"
```

---

### Task 7: Wire chain restart into pipeline executor

Integrate ChainRestart into `handle_unit_completion` following the same pattern as the missing-tool detector.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs` or integration test

**Step 1: Write the failing test**

Add a test in the pipeline executor test file (or create a focused integration test):

```elixir
describe "chain restart on merge failure" do
  test "creates restart chain when finish-branch outputs restart: true" do
    # Set up a pipeline state with a completed fan-out chain
    # where finish-branch wrote {"merged": false, "restart": true}
    # Verify: 5 new units created, original cleanup skipped, schedule_ready sent
  end

  test "marks original cleanup-worktree as skipped" do
    # After restart chain creation, the sibling cleanup-worktree should be :skipped
  end

  test "does not restart beyond max_restarts" do
    # After max restarts, the unit should fail and pipeline should pause/report
  end
end
```

The exact test structure depends on how the existing executor tests are set up. Match the existing test patterns in the file.

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --seed 0`
Expected: FAIL — restart detection not wired in

**Step 3: Wire into handle_unit_completion**

In `pipeline_executor.ex`, in the `:success` branch of `handle_unit_completion`, after the existing `maybe_expand_fan_out` / `maybe_create_assessor` / `maybe_expand_assessor_output` calls, add:

```elixir
# Chain restart: check if finish-branch signals restart
new_state = maybe_restart_chain(new_state, unit_id)
```

Implement the private function:

```elixir
defp maybe_restart_chain(state, unit_id) do
  output = Map.get(state.outputs, unit_id)
  output_data = if output, do: output.result, else: %{}

  case ChainRestart.maybe_restart(output_data, unit_id, state.units, state.dag) do
    :no_restart ->
      state

    {:restart, new_units, added_ids, skip_id} ->
      # Skip the original cleanup-worktree
      units = if skip_id do
        case Map.get(state.units, skip_id) do
          %WorkUnit{status: :pending} = skip_unit ->
            Map.put(state.units, skip_id, WorkUnit.skip(skip_unit))
          _ ->
            state.units
        end
      else
        state.units
      end

      # Merge new chain units
      units = Map.merge(units, new_units)
      TreePersistence.save(state.project_path, state.run_id, units)
      broadcast_state_change(state, Events.units_added(state.run_id, added_ids))
      %{state | units: units}

    :max_restarts_exceeded ->
      Logger.warning("Max restarts exceeded for #{unit_id}")
      broadcast_state_change(state, Events.pipeline_warning(state.run_id, "Max restarts exceeded for #{unit_id}"))
      state
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --seed 0`
Expected: PASS

**Step 5: Run full test suite**

Run: `mix test apps/orchestrator/test/ --seed 0`
Expected: All tests pass

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git add apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat: wire chain restart into pipeline executor"
```

---

### Task 8: Update seeder and existing tests

Some existing tests may reference the old seed DAG structure (worker, finish-dev nodes). Update them to use the new structure.

**Files:**
- Modify: Any test files that reference old node IDs (worker, finish-dev)
- Modify: `apps/orchestrator_web/test/orchestrator_web/seeder_test.exs` (consolidate new tests)

**Step 1: Find references to old node IDs**

Run: `grep -r '"worker"' apps/*/test/ --include='*.exs' -l`
Run: `grep -r '"finish-dev"' apps/*/test/ --include='*.exs' -l`

**Step 2: Update each reference**

Replace `"worker"` with `"implement"` and `"finish-dev"` with `"finish-branch"` where they refer to DAG node IDs or agent config names. Review each occurrence — some may be generic "worker" references unrelated to the agent config name.

**Step 3: Run full test suite**

Run: `mix test --seed 0`
Expected: All tests pass

**Step 4: Commit**

```bash
git add -A
git commit -m "test: update tests for skill-driven pipeline node IDs"
```

---

## Execution Order

Tasks 1-4 can proceed in any order (independent). Task 5 depends on Task 2 (needs new DAG). Tasks 6-7 depend on Task 1 (needs `:skipped` status). Task 8 should be last.

Suggested sequence: 1 → 2 → 3 → 4 → 5 → 6 → 7 → 8

## What Changes vs Current System

| Component | Before | After |
|-----------|--------|-------|
| Fan-out chain | 2 nodes (worker → code-review) | 5 nodes (setup-worktree → implement → code-review → finish-branch → cleanup-worktree) |
| Agent configs | worker, code-review, finish-dev | setup-worktree, implement, code-review (expanded), finish-branch, cleanup-worktree |
| WorkUnit status | 4 states | 5 states (+ skipped) |
| Merge failure | Manual intervention | Auto-assess, try easy fix, or restart chain |
| Seed skills | brainstorming, writing-plans | + using-git-worktrees, test-driven-development, requesting-code-review, finishing-a-development-branch |

## What Doesn't Change

- DAG format, agent config format
- Fan-out mechanism (already handles arbitrary chain lengths)
- Work unit state machine (extended, not replaced)
- Output file mechanism, context prompt injection
- Pipeline executor scheduling loop
- Image builder recovery (orthogonal)
- Pre-fan-out nodes (write-plan, prep-image, create-beads)
