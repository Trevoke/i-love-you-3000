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
- Docker with `docker sandbox` support
- Claude Code CLI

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

The server runs at `http://localhost:4000`.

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

