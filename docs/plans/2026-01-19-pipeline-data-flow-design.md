# Pipeline Data Flow Design

## Overview

Enable pipeline nodes to pass data to subsequent nodes, allowing the pipeline to flow from design document through to parallel worker execution.

## Pipeline Structure

```
write-plan → prep-image → create-beads → (fan-out) workers → code-review → finish-dev
```

The pipeline receives a `design_doc` path from the UI. Brainstorming happens with the lead agent before the pipeline starts, not as a pipeline step.

## Node Responsibilities

| Node | Input | Output |
|------|-------|--------|
| write-plan | design_doc path | implementation plan path |
| prep-image | implementation plan path | image name |
| create-beads | implementation plan path | list of bead IDs |
| workers (parallel) | single bead ID | bead completion status |
| code-review | all beads complete | review status |
| finish-dev | review complete | done |

## Output Mechanism

Each node writes its output to `.i-love-you-3000/pipeline-outputs/{node-id}.json` before exiting.

Example outputs:
```json
// write-plan.json
{"output_file": "docs/plans/2026-01-19-feature-impl.md"}

// prep-image.json
{"status": "success", "image": "orchestrator-agent-myproject"}

// create-beads.json
{"beads": ["bd-001", "bd-002", "bd-003"]}
```

## Prompt Injection

Pipeline executor injects context into each agent's prompt:

**First node (write-plan):**
```
[Pipeline context]
Design document: docs/designs/2026-01-19-feature-design.md

[Agent system prompt]
You are the write-plan agent...
```

**Subsequent nodes:**
```
[Pipeline context]
Previous step outputs:
- write-plan: {"output_file": "docs/plans/2026-01-19-feature-impl.md"}

[Agent system prompt]
You are the prep-image agent...
```

## Fan-Out Mechanism

After create-beads completes:
1. Read output: `{"beads": ["bd-001", "bd-002", "bd-003"]}`
2. Spawn up to `max_workers` workers in parallel
3. Each worker receives its bead ID in the prompt
4. Track active workers, spawn next bead as workers complete
5. When all beads complete, advance to code-review

## Components to Modify

1. **seed_dag.json** - Remove brainstorming, start at write-plan
2. **PipelineExecutor** - Add node_outputs state, read/inject outputs, implement fan-out
3. **Agent configs** - Add output file writing instructions
4. **Directory structure** - Create pipeline-outputs directory
