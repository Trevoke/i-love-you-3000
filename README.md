# I Love You 3000

An orchestrator for pipelines of sandboxed AI agents. You define a DAG of tasks, assign each node an agent with a system prompt and skills, and the orchestrator runs them in parallel Docker containers — scheduling work, isolating workspaces, and recovering from failures automatically.

## How It Works

A **pipeline** is a directed acyclic graph. Each node is a task. Each task gets an **agent** — a Claude Code instance running in its own Docker sandbox with a custom system prompt and a set of **skills** (markdown instructions that shape what the agent does). Edges define execution order. Fan-out splits work into parallel branches; fan-in collects results.

When you start a run, the orchestrator instantiates work units from the DAG template and begins scheduling. Agents that have no dependencies start immediately. As each completes, its dependents become eligible. You can watch progress in real time, send messages to running agents, retry failures, or stop the whole thing.

**Self-healing:** When an agent fails, the orchestrator can spawn recovery agents — an image-builder to fix the Docker environment, a retry node to re-attempt the work. Failed fan-in branches pause for human approval before continuing. The system creates new work units dynamically rather than having special-case recovery paths.

## Setup

Requires Elixir, Docker Desktop, and Claude Code CLI.

```bash
mix deps.get
mix phx.server    # http://localhost:4002
```

Authenticate Claude in a sandbox once per project:

```bash
docker sandbox run -w /path/to/your/project claude /login
```

If using an Anthropic Max subscription, credentials are forwarded automatically via `--credentials host`.

## Project Configuration

Each project lives in a directory with a `.ilyk3k/` folder:

```
your-project/
└── .ilyk3k/
    ├── dag.json              # Pipeline structure (nodes, edges, fan-out/fan-in)
    ├── agents/               # Agent configs (JSON: name, type, prompt, skills)
    │   ├── write-plan.json
    │   ├── implement.json
    │   └── code-review.json
    ├── skills/               # Skill definitions (markdown instructions)
    │   ├── tdd/SKILL.md
    │   └── review/SKILL.md
    ├── Dockerfile            # Custom agent image (optional)
    └── manifest.json         # Tool verification (optional)
```

The web UI at `/projects/{name}/pipeline` provides a visual editor for all of this — DAG structure on the left, node and agent config on the right.

## Architecture

Elixir/OTP umbrella with three apps:

| App | Role |
|-----|------|
| `orchestrator` | Pipeline execution, DAG scheduling, Docker sandbox management, work unit lifecycle |
| `orchestrator_web` | Phoenix LiveView UI — pipeline editor, agent management, run monitoring, real-time chat |
| `orchestrator_tui` | Terminal UI (term_ui) |

No database. All persistence is file-based (JSON configs, run state). Each project gets its own OTP supervision tree. State changes broadcast via PubSub — the UI subscribes to events, never couples to the executor.

## License

Private
