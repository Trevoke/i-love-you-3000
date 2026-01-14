# Container Lifecycle Design

## Overview

This document describes how the orchestrator manages Docker-sandboxed Claude Code containers: spawning, communication, and teardown.

## Container Types

Three container types with distinct lifecycles:

| Type | Purpose | Image | Spawn Trigger | Termination |
|------|---------|-------|---------------|-------------|
| **Lead** | User conversation (brainstorm/plan) | Simple "just claude" (pre-built) | User sends first message | Idle timeout (5 min) |
| **Worker** | Execute beads | Project-specific (may need tooling) | Auto on ready beads | Immediate after `result` event |
| **Image-builder** | Build project images | Has Docker permissions | Worker fails with "need tools" | After verification passes |

### Image Resolution for Workers

Cascade for determining which image to use:

1. User-specified image (explicit)
2. Tooling hints ("this is an Elixir project")
3. LLM detection from project files

**Optimistic start:** Workers launch with base image. If tools missing, worker marks bead as blocked with reason, dies, triggers image-builder.

## Communication Model

### CLI Interface

```bash
docker sandbox run claude \
  --input-format stream-json \
  --output-format stream-json \
  -p "initial prompt"
```

### Stream Format

Newline-delimited JSON (NDJSON).

Message flow:
```
orchestrator → stdin:  {"type": "user", "message": "..."}
container → stdout:    {"type": "assistant", ...}
container → stdout:    {"type": "result", "subtype": "success", ...}  # completion
```

### By Container Type

| Type | Input | Output | Completion Signal |
|------|-------|--------|-------------------|
| Lead | Streaming stdin (multi-turn) | Watch stdout for responses | Idle timeout (no input for 5 min) |
| Worker | Initial prompt only | Watch stdout | `result` event |
| Image-builder | Initial prompt (acceptance criteria) | Watch stdout | `result` event + verification |

## Worker Lifecycle

### Happy Path

```
1. BeadsWatcher detects ready bead (pending, no blockers)
2. Orchestrator spawns worker container with prompt:
   - Bead details (id, title, description)
   - Project context (codebase path, worktree if any)
   - Instructions to use beads CLI for updates
3. Worker executes, streams progress to stdout
4. Worker emits `result` event → orchestrator tears down container
5. BeadsWatcher sees bead marked complete
```

### Failure Path

```
1. Worker encounters error (crash, tool missing, stuck)
2. Worker writes context to bead before dying:
   - Worktree location (if created)
   - Error description
   - Work completed so far
3. Container dies (or orchestrator kills on timeout)
4. Bead reverts to `pending` with failure metadata
5. New worker can pick up bead, sees previous attempt context
```

### Missing Tools Path

```
1. Worker discovers missing tool (e.g., "mix not found")
2. Worker marks bead: blocked_reason = "need image update: elixir tooling"
3. Worker dies
4. Orchestrator spawns image-builder with:
   - Acceptance criteria: "must be able to run mix commands"
   - Project path (for Dockerfile location)
5. Image-builder writes Dockerfile, builds, verifies
6. Bead unblocks, new worker retries with updated image
```

## Lead Agent Lifecycle

### Spawn

```
1. User opens project in TUI
2. No lead exists yet (lazy)
3. User types first message
4. Orchestrator spawns lead container:
   - Simple "just claude" image (always ready)
   - Project codebase mounted
   - Initial prompt = user's message
5. Lead streams responses to TUI
```

### Ongoing Conversation

```
1. Lead is running, waiting on stdin
2. User types follow-up message
3. Orchestrator writes JSON to lead's stdin
4. Lead streams response to stdout
5. Repeat until idle timeout
```

### Idle Timeout

```
1. No user input for 5 minutes
2. Orchestrator terminates lead container
3. Session ID preserved in orchestrator state
```

### Resume Flow

```
1. User sends message after timeout
2. Orchestrator prompts: "Resume previous session or start fresh?"
3a. Resume → spawn with --resume <session_id>
3b. Fresh → spawn new session, discard old session_id
```

### Explicit Kill

User can `:kill lead` to terminate immediately. Session ID discarded (no resume option).

## Image-Builder Lifecycle

### Trigger

```
1. Worker marks bead blocked: "need image update: <reason>"
2. Worker dies
3. Orchestrator checks: is there already an image-builder for this project?
   - Yes → queue the request (one at a time per project)
   - No → spawn image-builder
```

### Execution

```
1. Orchestrator spawns image-builder container:
   - Special image with Docker build permissions
   - Custom base prompt/instructions for image building
   - Acceptance criteria from failed worker
   - Project codebase mounted

2. Image-builder:
   a. Analyzes acceptance criteria ("must run mix commands")
   b. Reads existing Dockerfile (if any) at docker/orchestrator/Dockerfile
   c. Updates or creates Dockerfile with required tooling
   d. Runs: docker build -t <project>:<version> .
   e. Spawns verification sandbox with new image
   f. Runs acceptance criteria in verification sandbox
   g. If passes → done; if fails → iterate
```

### Verification

```
1. Image-builder spawns a "normal" worker sandbox using new image
2. Runs the acceptance criteria (e.g., "mix --version")
3. Success → image-builder emits result, dies
4. Failure → image-builder iterates on Dockerfile
```

### Completion

```
1. Image-builder emits `result` event
2. Orchestrator tears down image-builder
3. Orchestrator updates project's current image tag
4. Blocked beads with "need image update" are unblocked
5. Workers can now spawn with new image
```

### Concurrency

- One image-builder per project max
- Multiple projects can have concurrent image-builders
- Requests queue if image-builder already running

### Dockerfile Location

`docker/orchestrator/Dockerfile` in project repo (versioned with code).

## Error Handling

### Container Crash (Unexpected)

```
1. Docker reports container died unexpectedly
2. Orchestrator detects via docker events or health check
3. For worker: bead reverts to pending with crash info
4. For lead: notify user, offer resume
5. For image-builder: log error, blocked beads stay blocked (manual intervention)
```

### Container Timeout (Stuck)

```
1. Worker hasn't emitted events for N minutes (configurable)
2. Orchestrator sends warning to TUI
3. User can:
   - Wait longer
   - Kill container (bead reverts to pending)
   - Inspect logs
```

### Docker Daemon Unavailable

```
1. Orchestrator detects connection lost
2. Pause all spawning
3. Alert user in TUI
4. Retry connection on interval
5. Resume when connection restored
```

### Resource Limits

```
1. Max concurrent workers (configurable)
2. BeadsWatcher computes: needed = min(ready_beads, max_workers - running_workers)
3. Excess ready beads wait in queue
```

### Bead Retry Limits

```
1. Bead tracks retry_count
2. After N failures (configurable), bead stays pending but flagged
3. TUI highlights "stuck" beads for human attention
4. User can: force retry, skip, or investigate
```

## Orchestrator Responsibilities

### What Orchestrator Manages

- Container spawning/teardown
- Stdin/stdout streaming to containers
- Image tag tracking per project
- Session ID tracking for lead agents
- Ready bead → worker matching
- Resource limits enforcement
- Health monitoring

### What Orchestrator Does NOT Manage

- Git worktrees (workers create via superpowers)
- Bead state (workers update via beads CLI)
- Task assignment (workers pull from beads)
- Merging/PRs (workers handle via superpowers)
- Blackboard (internal to workers)

## Data Flow

```
┌─────────────┐     watches      ┌─────────────┐
│ BeadsWatcher│◄────────────────►│.beads/*.jsonl│
└──────┬──────┘                  └─────────────┘
       │ ready beads
       ▼
┌─────────────┐     spawns       ┌─────────────┐
│ContainerMgr │─────────────────►│  Containers │
└──────┬──────┘                  └──────┬──────┘
       │                                │
       │ streams                        │ stdout (NDJSON)
       ▼                                ▼
┌─────────────┐                  ┌─────────────┐
│  TUI/Web    │◄─────────────────│ Phoenix Ch. │
└─────────────┘                  └─────────────┘
```

## Configuration

| Setting | Default | Notes |
|---------|---------|-------|
| Lead idle timeout | 5 minutes | Fixed |
| Max workers | Configurable | Per orchestrator |
| Stuck timeout | Configurable | Per orchestrator |
| Retry limit | Configurable | Per orchestrator |
