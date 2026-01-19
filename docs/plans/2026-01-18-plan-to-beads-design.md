# Plan-to-Beads Worker Design

## Overview

A worker that reads an implementation plan, extracts tasks with their dependencies, and creates beads using the `bd` CLI. This enables the swarm to automatically pick up work items after a plan is written.

## Placement in DAG

```
brainstorming → write-plan → [plan-to-beads] → fan-out → workers
```

The worker activates after the lead agent writes `docs/plans/*-implementation.md`, and before workers fan out to claim beads.

## Success Criteria

- Reads the most recent implementation plan
- Creates one bead per task with title, description, priority
- Sets up `blocks` dependencies between beads
- Beads appear in `bd ready` for workers to claim

## Skill Behavior

### 1. Read the Implementation Plan

Identify each `### Task N:` section as a distinct unit of work. Plans follow the structure from the `writing-plans` skill:

```markdown
### Task N: [Component Name]

**Files:**
- Create: `exact/path/to/file.py`
- Modify: `exact/path/to/existing.py`

**Step 1: Write the failing test**
...
**Step 2: Run test to verify it fails**
...
```

### 2. Assess Scaffold Opportunities

Before creating task beads, analyze whether a foundational structure would unlock parallelism:

**Examples of scaffolds:**
- Module files with type definitions and function signatures (empty implementations)
- Directory structure and basic interfaces
- Test file skeletons with pending/skip markers
- Data schemas/structs that multiple tasks will use

**Benefits:**
- Parallelism: Once scaffold exists, workers can implement different functions independently
- Easier merges: Workers fill in pre-defined slots rather than creating conflicting structures
- Guidance: Skeleton shows workers exactly where their code goes

### 3. Assess Dependencies

Analyze the plan to determine task dependencies:

- File references (if Task 3 modifies a file Task 2 creates, Task 3 depends on Task 2)
- Logical ordering (tests for a feature depend on the feature existing)
- Parallelization opportunities (independent components can run simultaneously)

Default to sequential if analysis is uncertain.

### 4. Create Beads

For each task (and scaffold if identified):

```bash
bd create "Task title" -d "Brief description" -t task -p 2
# Capture returned bead ID (e.g., proj-abc1)
```

### 5. Wire Dependencies

```bash
bd dep add <child-id> <parent-id>
```

- Scaffold (if created) blocks all first-level tasks
- Tasks block their dependents based on analysis
- Allow parallel execution where clearly independent

### 6. Report the Dependency Graph

```
Created 5 beads from implementation plan:

Scaffold: proj-a1b2 - Create module skeletons
  └─ Task 1: proj-c3d4 - Implement user module
  └─ Task 2: proj-e5f6 - Implement auth module (parallel with Task 1)
     └─ Task 3: proj-g7h8 - Wire integration
        └─ Task 4: proj-i9j0 - Final verification

Ready to start: proj-a1b2 (Scaffold)
```

## Error Handling

### bd not initialized
Run `bd init --prefix <project-name> --quiet` first. Detect project name from directory or `.i-love-you-3000/` config.

### Beads already exist for this plan
Check for existing beads with matching titles. Warn and let human decide whether to skip, update, or abort.

### Plan has no clear task structure
Fall back to treating the entire plan as a single bead. Flag for human review: "Could not identify distinct tasks."

### Dependency analysis uncertain
Default to sequential (safe but slower). Add note: "Dependencies assumed sequential - review for parallelization opportunities."

## DAG Integration

### DAG Node Definition

```json
{
  "id": "plan-to-beads",
  "name": "Break Down Plan",
  "description": "Convert implementation plan into beads with dependencies",
  "agent_config": "lead-default",
  "prompt": "Read the most recent implementation plan in docs/plans/ and create beads for each task. Assess whether a scaffold bead would enable parallelism. Analyze dependencies between tasks and wire them appropriately. Report the dependency graph when complete."
}
```

### Trigger Flow

1. `write-plan` node completes, writes `docs/plans/*-implementation.md`
2. DAG edge triggers `plan-to-beads` node
3. Agent reads plan, creates beads via `bd` CLI
4. `bd` auto-exports to `.beads/issues.jsonl`
5. BeadsWatcher detects file change
6. BeadsCoordinator spawns workers for `bd ready` beads

## What This Skill Does NOT Do

- Start working on beads (that's for workers)
- Modify the implementation plan
- Create beads for already-completed tasks
- Make decisions that should be human-reviewed (warns instead)
