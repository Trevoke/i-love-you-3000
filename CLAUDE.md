# I Love You 3000

A general-purpose orchestrator for parallel agent work. It coordinates multiple sandboxed AI agents executing tasks defined by a directed acyclic graph (DAG). Agents work in parallel, each isolated in its own Docker container, on arbitrary work: software development, research, documentation, system wrangling, or anything expressible as a DAG of tasks.

## Core Concepts

**DAG** - The central abstraction. A directed acyclic graph defines the structure of work. Nodes are tasks. Edges define execution order and data flow. The DAG supports arbitrary branching, fan-out (one node spawning parallel children), and fan-in (collecting results from parallel branches). DAGs are templates; each run creates a live work tree from the template.

**Agent** - An AI instance that executes a node. Each agent has a prompt, model configuration, and a set of skills. Agents run in isolated Docker containers and never share a process with the orchestrator.

**Skill** - A capability available to an agent. Skills are currently global (shared across all agents). Users create, edit, and remove skills to control what agents can do.

**Work Unit** - A runtime instance of a DAG node. Has a status (pending, running, completed, failed), dependencies on other units, and optional parent grouping. The full pipeline state is the set of all work units for a run.

**Workspace** - An isolated environment where an agent does its work. Parallel agents each get their own workspace so they don't interfere with each other. Workspaces have a lifecycle: they are allocated before work begins and cleaned up after results are merged back. This lifecycle is the same whether work succeeds or fails — "clean up and start over" is just deallocate and reallocate, not an exceptional path. Currently implemented as git worktrees. The workspace mechanism is not permanent; the requirement is isolation between parallel agents with the ability to merge results back.

**Shared Work State** - A mechanism for tracking work progress across git branches, agents, and parallel execution on the same codebase. Currently implemented via beads (a file-based tracking system). The storage backend is not permanent; the requirement is cross-branch, cross-agent work tracking.

**Blackboard** - A shared information space where agents within a pipeline can post and read information during execution. This enables agents to influence each other's work without direct coupling. Not yet implemented.

## Core User Behaviors

These are the things a user must always be able to do. Any feature work should preserve or enhance these capabilities.

**Configure** - Define DAGs that describe the structure of work. Create and edit agent configurations (prompt, model, skills). Add, edit, and remove skills available to agents. Configure project-level settings.

**Launch** - Start a pipeline run from a DAG template. The system instantiates work units from the template and begins scheduling.

**Monitor** - Observe the progress of all work units and agents in real time. See which units are pending, running, completed, or failed. See agent output as it happens. Available via both web UI and terminal UI.

**Steer** - Inject context or direction into a running agent to influence its work. The human can proactively add information mid-flow, not just react to system prompts. This is distinct from approval.

**Approve** - Decide whether to continue past failure points. When a fan-in collects results and some branches have failed, the system pauses and asks the human to review before proceeding. This is a reactive intervention triggered by the system.

**Retry** - Re-run failed work units. A failed unit can be retried without restarting the entire pipeline.

**Stop** - Halt a running pipeline. Running agents are terminated and their units marked as failed.

## Architectural Decisions

These are constraints on how the system is built. They are not implementation details - they define the shape of the system. Violating them requires explicit discussion.

**The DAG is the central abstraction.** All work is expressed as a DAG of tasks. Nodes are tasks, edges define ordering and data flow. The DAG supports arbitrary branching, fan-out, and fan-in. Never introduce a parallel execution mechanism that bypasses the DAG. The current implementation supports a subset of this vision - expanding it is ongoing work.

**Dynamic work creation is a general capability.** Any node can spawn new work units at runtime - recovery work, follow-up tasks, fan-out children, assessor-generated work. These are all instances of the same mechanism. Never build a recovery or expansion feature as a special case that can't be generalized. The current implementation handles this for fan-out and a limited set of error recovery scenarios; it should be extended to be generic.

**Agents are sandboxed in Docker containers.** Each agent runs in its own container. The orchestrator never executes agent work in its own process. Never allow agent code to run outside a sandbox, even for convenience or speed.

**OTP supervision provides crash isolation.** Each project gets its own supervision tree. A crash in one pipeline cannot take down another pipeline or another project. Never bypass the supervision tree by spawning unsupervised processes. This is core Erlang/OTP discipline.

**PubSub decouples execution from everything else.** State changes in the executor are broadcast via Phoenix PubSub. UI layers, future reasoning systems, and any other consumers subscribe to events. Never couple the executor directly to a specific consumer.

**Pipeline state is a flat map of work units.** The work tree is `%{unit_id => %WorkUnit{}}` - a flat map keyed by unit ID, not a nested tree. Tree structure is encoded via `parent` and `blocked_by` fields on each unit. This enables simple persistence, O(1) lookups, and straightforward queries for ready/completed units. Never introduce nested data structures for pipeline state.

**Agents have skills, and skills are user-managed.** A DAG node is associated with an agent. An agent has an arbitrary set of skills available to it. Skills are currently global. Users must be able to add, edit, and remove skills. Never hardcode agent capabilities that should be expressed as skills.

**The shared work state backend is not settled.** The requirement is tracking work progress across git branches, agents, and parallel execution on the same codebase. Beads (file-based tracking) is the current implementation. Don't over-invest in bead-specific infrastructure; keep the interface abstract enough to swap backends.

**The umbrella app separation reflects real boundaries.** `orchestrator` is core logic and execution. `orchestrator_web` is the Phoenix web UI and API. `orchestrator_tui` is the terminal UI. Dependencies flow inward: UI apps depend on orchestrator, never the reverse. Never put execution logic in a UI app or UI concerns in the orchestrator.

## Technology

Elixir/OTP. Phoenix for web. LiveView for real-time UI. term_ui for terminal UI. Docker for agent sandboxing. JSON (Jason) for serialization. Req for HTTP. No database - persistence is file-based. Port 4002 for web (avoids conflict with Docker sandbox daemon on 4000-4001).
