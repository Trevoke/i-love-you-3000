# Pipeline Execution Design

## Overview

Enable users to execute DAG pipelines from design documents, with visual progress tracking, checkpoint approvals, parallel bead execution, and intelligent error handling.

## Entry Point

### Starting a Pipeline

1. User clicks "Start Pipeline" button in dashboard header
2. Modal shows list of design docs from `docs/plans/*-design.md`
3. Filtered to exclude docs already tracked in `.i-love-you-3000/pipeline-runs.json`
4. User selects a design doc, optionally adjusts `max_workers` (default from project settings)
5. User clicks "Start"

### Pipeline Run Tracking

```json
// .i-love-you-3000/pipeline-runs.json
{
  "runs": [
    {
      "id": "run-abc123",
      "design_doc": "docs/plans/2026-01-19-auth-system-design.md",
      "started_at": "2026-01-19T10:30:00Z",
      "status": "running | paused | completed | failed",
      "current_node": "write-plan",
      "completed_nodes": ["brainstorming"],
      "max_workers": 3
    }
  ]
}
```

### First Node Input

Pipeline passes the design doc path to the first node's agent:
- Prompt: `"Execute this pipeline step. Design doc: docs/plans/2026-01-19-auth-system-design.md"`
- Agent uses Read tool to access the doc and proceed

## Node Progression

### Auto-Progression

When an agent completes (`result` message with `subtype: success`), the pipeline executor automatically starts the next node. The next node receives a prompt referencing artifacts from previous nodes.

### Checkpoints

Configured on agent config with `requires_approval: true`:

```json
// .i-love-you-3000/agents/write-plan.json
{
  "name": "write-plan",
  "type": "worker",
  "skills": ["write-plan"],
  "requires_approval": true,
  "system_prompt": "..."
}
```

When a checkpoint node completes:
- Pipeline pauses
- UI highlights the node (yellow/pulsing)
- User reviews artifact, clicks "Approve & Continue" or "Abort Pipeline"

### Artifact References

Each node type has expected output locations:
- `write-plan` → `docs/plans/*-implementation.md`
- `create-beads` → `.beads/issues.jsonl`
- `subagent-dev` → code changes in worktree
- `code-review` → review comments / approved status
- `finish-dev` → merged branch

Next node's prompt includes artifact path from previous node.

## Parallel Execution (Fan-Out / Fan-In)

### Fan-Out Trigger

When a node with `fan_out: true` edge completes:
1. Pipeline looks for `.beads/issues.jsonl`
2. `BeadsCoordinator` takes over:
   - Watches beads file
   - Spawns workers for beads with `status: pending` and no blockers
   - Respects `max_workers` limit from pipeline run config

### Worker Assignment

- Each worker gets a bead ID
- Uses agent config from fan-out target node (e.g., `subagent-dev`)
- Prompt: `"Execute bead: <bead-id>. Bead file: .beads/issues.jsonl"`
- Workers update bead status as they progress

### Fan-In Completion

- Pipeline watches `.beads/issues.jsonl` for all beads to reach `status: completed`
- Once complete, proceeds to fan-in target node (e.g., `code-review`)
- Fan-in node receives: `"All beads completed. Review the work in .beads/issues.jsonl"`

### Partial Failure

- Fan-in waits while beads are incomplete
- Failed beads can be retried via agent failure handling
- User can manually mark beads as skipped to unblock

## Error Handling

### Agent-Level Failure Prompt

```json
// .i-love-you-3000/agents/finish-dev.json
{
  "name": "finish-dev",
  "type": "worker",
  "skills": ["finish-dev"],
  "on_failure_prompt": "The merge failed. Evaluate the error: if it's a simple conflict, attempt to resolve it. If the changes are fundamentally incompatible, recommend restarting this bead from scratch."
}
```

### Failure Flow

1. Agent fails (error result or unexpected state)
2. Pipeline spawns same agent with `on_failure_prompt` plus error context
3. Agent evaluates and responds with action:
   - `{"action": "retry"}` - try original task again
   - `{"action": "fixed", "description": "..."}` - issue resolved, continue
   - `{"action": "restart_bead", "bead_id": "..."}` - scrap work, restart bead
   - `{"action": "pause", "reason": "..."}` - needs human intervention
4. Pipeline executes action or pauses for user

### Default Behavior

If no `on_failure_prompt` specified, pipeline pauses and shows error to user.

## Configuration

### Project Settings

```json
// .i-love-you-3000/settings.json
{
  "max_workers": 3
}
```

Editable in Settings UI. Per-run override available in "Start Pipeline" dialog.

### Agent Config Fields

| Field | Type | Description |
|-------|------|-------------|
| `requires_approval` | boolean | Pause pipeline after this node for user approval |
| `on_failure_prompt` | string | Prompt for agent to evaluate failures and decide action |

## UI Changes

### Dashboard Header

- "Start Pipeline" button next to "Edit Pipeline"
- Running indicator: `"Pipeline: write-plan (2/6)"` with status dot

### DAG Progress Panel

Replaces current placeholder with visual pipeline:
- Nodes as boxes, edges as arrows
- Colors: gray (pending), blue (running), green (completed), yellow (waiting approval), red (failed)
- Fan-out/fan-in visualized with branching arrows
- During fan-out: `"3/7 beads completed"` progress
- Click node → side panel with agent output stream

### Activity Feed

- Pipeline context prefix: `"[write-plan]"` on messages from pipeline agents
- System messages: `"Pipeline: write-plan completed, starting create-beads"`

### Approval UI

- Checkpoint node pulses yellow when awaiting approval
- Click shows: artifact preview, "Approve & Continue", "View Full Output", "Abort Pipeline"

## Architecture

### PipelineExecutor Module

```
Orchestrator.PipelineExecutor (GenServer per running pipeline)
├── Loads DAG from project
├── Tracks current node, completed nodes, status
├── Spawns agents via SandboxSupervisor
├── Listens to agent completion via PubSub
├── Handles fan-out → BeadsCoordinator handoff
├── Watches beads file for fan-in completion
└── Persists state to pipeline-runs.json
```

### Lifecycle

1. User starts pipeline → `PipelineExecutor.start_link(project_path, design_doc, opts)`
2. Executor loads DAG, finds first node, spawns agent
3. On agent completion → checks for checkpoint, proceeds or pauses
4. On fan-out edge → starts BeadsCoordinator, monitors beads
5. On fan-in completion → spawns next node's agent
6. On final node completion → marks pipeline complete, cleans up

### Supervision

- `PipelineExecutor` supervised under `Orchestrator.ProjectSupervisor`
- Crash recovery: reloads state from `pipeline-runs.json`, resumes from last position
- Multiple pipelines can run per project (different design docs)

### PubSub Topics

- `pipeline:<project_id>` - pipeline state changes (for UI updates)
- `sandbox:<project_id>` - agent output (existing)

## Summary

The pipeline execution system transforms the static DAG editor into a live orchestration engine:

1. **Design docs as seeds** - Brainstorming produces design docs, pipelines consume them
2. **Visual progress** - DAG shows real-time execution state with clickable nodes
3. **Controlled automation** - Auto-progress with configurable checkpoints for review
4. **Parallel execution** - Fan-out to beads, fan-in when all complete
5. **Intelligent failure handling** - Agents evaluate their own failures and decide recovery strategy
