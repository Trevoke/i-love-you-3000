# I Love You 3000

A GenAI agentic orchestrator that coordinates multiple Docker-sandboxed Claude Code instances working in parallel on software development tasks.

## Overview

I Love You 3000 manages a swarm of AI agents that collaborate on codebases using Steve Yegge's "beads" system for task coordination. It provides:

- **Parallel execution** - Multiple Claude Code instances work on independent tasks simultaneously
- **Docker sandboxing** - Each agent runs in an isolated container with controlled access
- **Real-time coordination** - Agents communicate progress via Phoenix channels
- **Terminal UI** - lazygit/k9s-style interface for monitoring and interaction

## Architecture

This is an Elixir umbrella application with three components:

| App | Purpose |
|-----|---------|
| `orchestrator` | Core logic: container lifecycle, bead watching, scaling |
| `orchestrator_web` | Phoenix API and WebSocket channels |
| `orchestrator_tui` | Terminal UI using term_ui |

## Requirements

- Erlang/OTP 28+ (required for term_ui native terminal mode)
- Elixir 1.18+
- Docker Desktop with `docker sandbox` support
- Claude Code CLI

### Docker Desktop Configuration

The orchestrator runs Claude Code agents inside Docker sandboxes that need access to your project directories. You must configure Docker Desktop to allow file sharing for your projects:

1. Open Docker Desktop → Settings → Resources → File Sharing
2. Add the directory containing your projects (e.g., `/home/youruser/src/projects`)
3. Click "Apply & Restart"

**Security note:** Only share the specific directories containing projects you want to work with. Avoid sharing your entire home directory.

If file sharing is not configured, sandbox creation will fail with:
```
The path /your/project/path is not shared from the host and is not known to Docker.
```

### Sandbox Authentication

Before orchestrating a project, you must authenticate Claude Code in a sandbox for that project:

```bash
docker sandbox run -w /path/to/your/project claude /login
```

This opens a browser for OAuth authentication. Credentials are stored per-sandbox and persist across sessions. You only need to do this once per project.

## Getting Started

```bash
# Install dependencies
mix deps.get

# Run tests
mix test
```

## Usage

### Start the Web Backend

The Phoenix server provides the API and WebSocket channels:

```bash
# Start in foreground
mix phx.server

# Or start in iex for debugging
iex -S mix phx.server
```

The server runs at `http://localhost:4002` (port 4002 to avoid conflict with Docker Sandbox daemon which uses 4000-4001).

### Start the Terminal UI

In a separate terminal, launch the TUI:

```bash
mix run run_tui.exs
```

### TUI Key Bindings

| Key | Action |
|-----|--------|
| `Tab` | Cycle between panels |
| `j`/`k` or arrows | Navigate up/down |
| `Enter` | Select item |
| `q` | Quit |

## Project Structure

```
apps/
├── orchestrator/          # Core orchestration logic
│   └── lib/orchestrator/
│       ├── sandbox_supervisor.ex  # Container lifecycle management
│       ├── beads_watcher.ex       # Monitors .beads/ for ready tasks
│       ├── scaler.ex              # Computes worker spawn count
│       └── sandbox/               # Docker sandbox runners
├── orchestrator_web/      # Phoenix API layer
│   └── lib/orchestrator_web_web/
│       └── channels/              # Real-time communication
└── orchestrator_tui/      # Terminal interface
    └── lib/orchestrator_tui/
        ├── app.ex                 # Elm-architecture TUI
        └── connection.ex          # WebSocket client
```

## License

Private

