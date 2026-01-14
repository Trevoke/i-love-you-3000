# GenAI Agentic Orchestrator Design

## Overview

An Elixir-based orchestrator service that coordinates multiple Docker-sandboxed Claude Code instances working in parallel on codebases, using beads for task tracking and work coordination.

### Core Problem

Speed. Sequential Claude Code work is too slow. Parallelization is the answer, but it introduces:
- Context rebuilding (agents re-reading code repeatedly)
- Merge conflicts (parallel work colliding)

### Solution

An orchestrator that:
- Manages multiple Docker-sandboxed Claude Code instances
- Uses **beads** as the coordination backend and communication bus
- Supports **multiple codebases** simultaneously
- Provides **terminal UI** (v1), other UIs later
- Spawns workers adaptively based on unblocked beads

## Architecture

```
┌────────────────────────────────────────────────────────────┐
│                    Phoenix Backend                          │
│                                                            │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────────┐ │
│  │ ContainerMgr │  │ BeadsWatcher │  │ ProjectRegistry  │ │
│  │ (GenServer)  │  │ (FileSystem) │  │ (multiple repos) │ │
│  └──────────────┘  └──────────────┘  └──────────────────┘ │
│                                                            │
│  ┌─────────────────────────────────────────────────────┐  │
│  │ Phoenix Channels (WebSocket)                        │  │
│  │ - Agent events, beads updates, user commands        │  │
│  └─────────────────────────────────────────────────────┘  │
└────────────────────────────────────────────────────────────┘
                          │
                          │ WebSocket
                          ▼
┌────────────────────────────────────────────────────────────┐
│                  term_ui TUI Client                        │
│  ┌────────────┐ ┌────────────┐ ┌────────────────────────┐ │
│  │ Agents     │ │ Beads      │ │ Agent Detail /         │ │
│  │ Panel      │ │ Panel      │ │ Chat Panel             │ │
│  └────────────┘ └────────────┘ └────────────────────────┘ │
└────────────────────────────────────────────────────────────┘
```

### What the Orchestrator Does NOT Do

- Manage git worktrees (agents do via superpowers skills)
- Assign tasks to agents (agents pull from beads)
- Handle merging/PRs (agents do via superpowers skills)
- Manage blackboard (internal to agents/codebase)

## Agent Model

- Orchestrator spawns agents, but agents are autonomous
- Agents use superpowers skills internally (TDD, debugging, etc.)
- Agents interact with beads directly for work items
- Agents share knowledge via **blackboard** (mutable, per-codebase)
- Agents subscribe to blackboard entries; get notified on change (notify only)

### Agent Types

- **Lead agent**: User's primary interface for brainstorm/planning
- **Worker agents**: Spawned by orchestrator to handle ready beads

### Communication

- All coordination through beads files (agents write, orchestrator watches)
- Container stdout/stderr captured for debugging/logging
- No direct messaging between orchestrator and Claude Code process

## Container Management

### ContainerMgr Responsibilities

- Spawn Claude Code containers on demand
- Mount codebase directories into containers (read-write)
- Inject beads CLI and configuration
- Track container health (heartbeat/healthcheck)
- Terminate containers on completion or timeout
- Enforce resource limits (CPU, memory, network)

### Container Spec

```elixir
%Container{
  id: "agent-a1b2c3",
  project_id: "my-project",
  codebase_path: "/home/user/repos/my-app",
  status: :running | :idle | :terminated,
  started_at: ~U[...],
  current_bead: "bd-x7y8"
}
```

### Security Model

- Each container runs as unprivileged user
- Network: can reach external APIs (Claude, GitHub), blocked from host services
- Filesystem: only mounted codebase + beads dir, read-only system
- No access to host Docker socket
- Secrets injected via environment (API keys)

## Beads Integration

### BeadsWatcher Responsibilities

- Watch `.beads/*.jsonl` files for changes (via `file_system` lib)
- Parse bead state: id, status, dependencies, assignee
- Compute "ready" beads (unblocked, not assigned)
- Notify ContainerMgr when ready beads exceed idle workers
- Track bead → agent assignment
- Aggregate progress for UI

### Data Model

```elixir
%Bead{
  id: "bd-a1b2",
  project_id: "my-project",
  title: "Implement user auth",
  status: :pending | :in_progress | :completed,
  blocked_by: ["bd-c3d4"],
  assigned_to: "agent-x7y8" | nil,
  parent: "bd-epic-1"
}
```

### Scaling Logic

```
ready_beads = beads where status == :pending AND blocked_by == []
idle_agents = agents where status == :idle
needed = min(ready_beads - idle_agents, max_agents - current_agents)

if needed > 0, spawn `needed` new containers
```

### Agent Assignment

- Agent starts, runs `bd ready` to find available work
- Agent picks a bead and marks it in-progress
- Orchestrator sees the change, updates its tracking
- No central assignment - agents self-coordinate via beads

## User Interaction

### Interaction Modes

- **Chat with lead agent**: Primary conversation for brainstorm/planning
- **Direct addressing**: `@worker-c3d4 show me your progress`
- **Watch mode**: Observe progress during parallel execution, intervene when needed

### TUI Layout (lazygit-style)

```
┌─────────────────────────────────────────────────────────────┐
│ [Project: my-app] [Agents: 4 running] [Beads: 12/47]   [?]  │
├──────────────┬──────────────┬───────────────────────────────┤
│ AGENTS       │ BEADS        │ DETAIL                        │
│              │              │                               │
│ > lead-a1b2  │ ✓ bd-001     │ Agent: worker-c3d4            │
│   [chatting] │ ✓ bd-002     │ Status: working               │
│              │ ◐ bd-003 ←   │ Bead: bd-003 "Add login API"  │
│   worker-c3d4│ ◐ bd-004     │                               │
│   [working]  │ ○ bd-005     │ ─────────────────────────────│
│              │ ○ bd-006     │ [Live output]                 │
│   worker-e5f6│   blocked    │ > Reading auth_controller.ex  │
│   [working]  │              │ > Implementing endpoint...    │
│              │              │                               │
├──────────────┴──────────────┴───────────────────────────────┤
│ > Talk to lead agent: _                                     │
└─────────────────────────────────────────────────────────────┘
```

### Key Bindings

- `Tab` - cycle panels
- `j/k` - navigate lists
- `Enter` - select/expand
- `c` - chat mode
- `q` - quit

### Commands

- `:spawn 2` - force spawn workers
- `:kill agent-id` - terminate agent
- `:pause` - pause spawning

## Data Flow & Events

### Channel Topics

- `project:{id}` - beads updates, agent events for a project
- `agent:{id}` - specific agent output stream
- `user:{id}` - user commands, responses

### Event Types

```elixir
# Beads → UI
%{event: "bead_updated", bead: %Bead{}}
%{event: "progress", completed: 12, total: 47}

# Container → UI
%{event: "agent_spawned", agent: %Container{}}
%{event: "agent_output", agent_id: "x", line: "Reading file..."}
%{event: "agent_terminated", agent_id: "x", reason: :completed}

# UI → Backend
%{command: "chat", to: "lead", message: "..."}
%{command: "spawn", count: 2}
%{command: "kill", agent_id: "x"}
```

### State Storage

- Beads: authoritative in `.beads/` files (git-backed)
- Container state: in-memory (ETS or GenServer state), ephemeral
- Project registry: config file or database (for multi-project)

## Error Handling & Fault Tolerance

### Container Failures

| Failure | Detection | Response |
|---------|-----------|----------|
| Container crash | Docker event / healthcheck | Mark bead as failed, notify UI, optionally respawn |
| Agent stuck | No bead progress for N minutes | Notify user, offer kill/restart |
| Agent error | Writes error to beads | Surface in UI, bead stays in-progress |
| Docker daemon down | Connection lost | Alert user, pause spawning |

### Supervision Tree

```
Application
└── MainSupervisor (one_for_one)
    ├── ProjectRegistry (GenServer)
    ├── ContainerMgr (GenServer)
    ├── BeadsWatcherSupervisor (one_for_one)
    │   └── BeadsWatcher per project (GenServer)
    └── Phoenix.Endpoint
```

### Bead Failure Policy

- Failed bead stays `in_progress` with error annotation
- User decides: retry (reassign), skip (mark complete anyway), or fix manually
- No automatic retry without user consent

### Recovery

- On orchestrator restart: scan Docker for running containers, rebuild state
- On container restart: agent reads beads, resumes or picks new work
- Beads are durable (git-backed) - never lose work tracking

### Graceful Shutdown

- SIGTERM → notify agents to wrap up current work
- Wait N seconds for agents to checkpoint
- Force kill remaining containers
- Persist any in-memory state needed for restart

## Project Structure

```
i_love_you_3000/
├── apps/
│   ├── orchestrator/        # Core logic
│   │   ├── lib/
│   │   │   ├── container_mgr.ex
│   │   │   ├── beads_watcher.ex
│   │   │   ├── project_registry.ex
│   │   │   └── docker/
│   │   │       ├── client.ex
│   │   │       └── container.ex
│   │   └── test/
│   │
│   ├── orchestrator_web/    # Phoenix backend
│   │   ├── lib/
│   │   │   ├── channels/
│   │   │   │   ├── project_channel.ex
│   │   │   │   └── agent_channel.ex
│   │   │   └── endpoint.ex
│   │   └── test/
│   │
│   └── orchestrator_tui/    # term_ui client
│       ├── lib/
│       │   ├── app.ex
│       │   ├── panels/
│       │   │   ├── agents_panel.ex
│       │   │   ├── beads_panel.ex
│       │   │   └── detail_panel.ex
│       │   └── websocket_client.ex
│       └── test/
│
├── config/
├── mix.exs
└── docker/
    └── claude_code/
        └── Dockerfile
```

## Testing Strategy

- **Unit**: BeadsWatcher parsing, scaling logic, event transforms
- **Integration**: ContainerMgr with Docker (use testcontainers or mock)
- **E2E**: TUI ↔ Phoenix ↔ mock agent (scripted beads changes)

## Out of Scope for v1

- Web UI
- Multi-user / auth
- Remote orchestrator (runs locally)
- Blackboard implementation (agents handle internally)
- Billing / usage tracking

## Completion Criteria

Work is "finished" when:
- **Task level**: Bead marked complete
- **Feature level**: All beads in epic done, branches merged, tests pass

Git lifecycle (worktrees, branches, PRs, merges) handled by agents via superpowers skills.

## Key Libraries

- **term_ui** - Terminal UI framework (v0.2.0)
- **Phoenix** - Web framework / WebSocket channels
- **file_system** - File watching for beads
- **Docker API client** - TBD (possibly `docker_api` or direct HTTP)

## Open Questions

1. Project naming (currently "i_love_you_3000")
2. Docker client library choice
3. Blackboard implementation details (deferred to agents)
