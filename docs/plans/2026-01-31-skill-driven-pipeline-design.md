# Skill-Driven Default Pipeline Design

## Overview

Restructure the default pipeline so each fan-out branch follows the superpowers skill workflow. Each step becomes its own DAG node with a dedicated agent config and minimum skill set. System prompts guide agents to use their assigned skills.

## Pipeline Structure

```
write-plan → prep-image → create-beads ──fan_out──▶

  setup-worktree → implement → code-review → finish-branch → cleanup-worktree

◀──fan_in── pipeline-complete
```

**Pre-fan-out** (unchanged): write-plan, prep-image, create-beads.

**Fan-out chain** (5 nodes, instantiated per bead):

| Node | Purpose | Skills | Key behavior |
|------|---------|--------|--------------|
| setup-worktree | Create isolated git worktree off core branch | using-git-worktrees | Outputs worktree path and branch name |
| implement | TDD on the bead's task | test-driven-development | Works in worktree, commits there |
| code-review | Review changes, fix issues via TDD | requesting-code-review, test-driven-development | Reviews diff, fixes what it finds |
| finish-branch | Merge worktree branch back to core | finishing-a-development-branch | Optimistic merge; on conflict: assess difficulty, try easy fix or trigger chain restart |
| cleanup-worktree | Remove worktree | using-git-worktrees | Cleanup only; runs on success path |

**Fan-in:** pipeline-complete confirms all branches merged.

## Seed DAG

```json
{
  "nodes": [
    {"id": "write-plan", "agent_config": "write-plan", "name": "Write Implementation Plan"},
    {"id": "prep-image", "agent_config": "prep-image", "name": "Prepare Project Image"},
    {"id": "create-beads", "agent_config": "create-beads", "name": "Create Beads", "produces_work": true},
    {"id": "setup-worktree", "agent_config": "setup-worktree", "name": "Setup Worktree"},
    {"id": "implement", "agent_config": "implement", "name": "Implement (TDD)"},
    {"id": "code-review", "agent_config": "code-review", "name": "Code Review"},
    {"id": "finish-branch", "agent_config": "finish-branch", "name": "Finish Branch"},
    {"id": "cleanup-worktree", "agent_config": "cleanup-worktree", "name": "Cleanup Worktree"},
    {"id": "pipeline-complete", "name": "Pipeline Complete"}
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

## Agent Configs

### setup-worktree

```json
{
  "name": "setup-worktree",
  "type": "worker",
  "skills": ["using-git-worktrees"],
  "system_prompt": "You set up isolated workspaces for parallel development.\n\nWhen invoked:\n1. Read the bead context from the pipeline context above\n2. Use the using-git-worktrees skill to create a worktree branching from the core branch\n3. Name the branch after the bead ID\n4. Write output: {\"worktree_path\": \"...\", \"branch_name\": \"...\"}"
}
```

### implement

```json
{
  "name": "implement",
  "type": "worker",
  "skills": ["test-driven-development"],
  "system_prompt": "You implement work units using test-driven development.\n\nWhen invoked:\n1. Read the bead details and worktree path from the pipeline context above\n2. cd into the worktree\n3. Use the test-driven-development skill: write failing test, make it pass, refactor\n4. Commit your work to the worktree branch\n5. Write output: {\"summary\": \"...\", \"files_changed\": [...], \"tests_added\": [...]}"
}
```

### code-review

```json
{
  "name": "code-review",
  "type": "worker",
  "skills": ["requesting-code-review", "test-driven-development"],
  "system_prompt": "You review implementations and fix issues you find.\n\nWhen invoked:\n1. Read the worktree path and implementation summary from the pipeline context above\n2. cd into the worktree\n3. Review the diff against the base branch\n4. If issues found: use test-driven-development to fix them, commit fixes\n5. Write output: {\"review_passed\": true/false, \"issues_found\": [...], \"issues_fixed\": [...]}"
}
```

### finish-branch

```json
{
  "name": "finish-branch",
  "type": "worker",
  "skills": ["finishing-a-development-branch"],
  "system_prompt": "You merge completed work back into the core branch.\n\nWhen invoked:\n1. Read the worktree path and branch name from the pipeline context above\n2. Attempt to merge the branch into the core branch\n3. If merge succeeds: write output {\"merged\": true}\n4. If conflict:\n   a. Assess difficulty\n   b. If easy: resolve, commit, write {\"merged\": true, \"conflict_resolved\": true}\n   c. If hard or resolution fails: clean up the worktree, write {\"merged\": false, \"restart\": true}"
}
```

### cleanup-worktree

```json
{
  "name": "cleanup-worktree",
  "type": "worker",
  "skills": ["using-git-worktrees"],
  "system_prompt": "You clean up worktrees after work is complete.\n\nWhen invoked:\n1. Read the worktree path from the pipeline context above\n2. Remove the worktree with git worktree remove\n3. Delete the branch if it was merged\n4. Write output: {\"cleaned\": true}"
}
```

## Merge Failure Recovery (Chain Restart)

When finish-branch outputs `{"merged": false, "restart": true}`, the executor detects this and creates a new 5-unit chain for the same bead. This uses the same dynamic work creation mechanism as image builder recovery.

### Detection

In `handle_unit_completion`, after finish-branch completes, check output for `restart: true`.

### Recovery chain

```
Original chain (bead-42):
  bead-42-setup-worktree   ✓ completed
  bead-42-implement        ✓ completed
  bead-42-code-review      ✓ completed
  bead-42-finish-branch    ✓ completed (merged: false, restart: true)
  bead-42-cleanup-worktree   marked skipped (finish-branch already cleaned up)

New chain:
  bead-42-r1-setup-worktree    blocked_by: [bead-42-finish-branch]
  bead-42-r1-implement         blocked_by: [bead-42-r1-setup-worktree]
  bead-42-r1-code-review       blocked_by: [bead-42-r1-implement]
  bead-42-r1-finish-branch     blocked_by: [bead-42-r1-code-review]
  bead-42-r1-cleanup-worktree  blocked_by: [bead-42-r1-finish-branch]
```

### Key properties

- finish-branch completes successfully — its output says "restart needed," which is a decision, not a failure.
- The new chain's first unit blocks on finish-branch, so it starts immediately (finish-branch is already done).
- The original cleanup-worktree is marked as skipped when the restart chain is created (finish-branch already cleaned up).
- The new worktree branches from the current core branch, which has advanced since the original attempt.
- The implement node starts fresh — no reuse of previous work.
- The `r1` suffix increments on each restart (`r2`, `r3`, ...).
- A configurable max restart count (default 3) prevents infinite loops.

### Executor mechanism

Same pattern as image builder recovery:

1. Detect restart signal in output
2. Build new WorkUnit chain with appropriate blocked_by and parent
3. Mark original cleanup-worktree as skipped
4. Map.merge into state.units
5. Persist via TreePersistence
6. Broadcast :units_added
7. send(self(), :schedule_ready)

## Global Skills

These must exist in `~/.i-love-you-3000/skills/` as directories with `SKILL.md` files:

| Skill | Used by |
|-------|---------|
| using-git-worktrees | setup-worktree, cleanup-worktree |
| test-driven-development | implement, code-review |
| requesting-code-review | code-review |
| finishing-a-development-branch | finish-branch |

The skill content is the superpowers skill content. Skills are injected into sandbox containers via the existing skill mounting mechanism.

## Changes vs Current Seed

**Replaced:**
- worker agent config → implement
- code-review agent config → code-review (expanded with TDD skill)
- finish-dev agent config → finish-branch + cleanup-worktree

**New:**
- setup-worktree agent config and DAG node
- cleanup-worktree agent config and DAG node
- pipeline-complete DAG node (lightweight fan-in target)
- Chain restart detector in executor (same pattern as image builder)

**Unchanged:**
- write-plan, prep-image, create-beads (pre-fan-out)
- DAG format, agent config format, fan-out mechanism
- Work unit state machine, output file mechanism, scheduling
- Skill injection into containers
