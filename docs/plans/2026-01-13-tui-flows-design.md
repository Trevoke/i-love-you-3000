# TUI Flows Design

## Overview

The TUI has two primary modes:

**Dashboard Mode** (default)
- Three-panel layout: Agents, Beads, Detail
- Monitor running workers, view bead status
- Quick actions via keyboard shortcuts

**Chat Mode** (press `c`)
- Full-screen split view
- Left: Conversation with lead agent
- Right: Agent activity (tool calls, file reads)
- Focused interaction for brainstorming/planning

**Project Selection** (on startup)
- Accept path as CLI argument: `mix run run_tui.exs /path/to/project`
- If no argument: show recent projects selector
- Store recent projects in `~/.config/orchestrator/recent.json`

**Connection Behavior**
- Auto-connect to backend on project selection
- Show existing beads/agents immediately
- Don't auto-spawn anything - user initiates

---

## Dashboard Mode

**Layout**
```
┌─────────────────────────────────────────────────────────────┐
│ Orchestrator TUI              [connected] project: my-app   │
├──────────────────────┬──────────────────────────────────────┤
│ [Agents]             │ [Detail]                             │
│ > worker-1 [running] │ Agent: worker-1                      │
│   worker-2 [running] │ Bead: implement-auth                 │
│   lead [idle]        │ Status: running                      │
├──────────────────────┤ Started: 2 min ago                   │
│ [Beads]              │                                      │
│ > implement-auth     │ Recent activity:                     │
│   add-tests          │  Reading lib/auth.ex                 │
│   update-docs        │  Running mix test                    │
└──────────────────────┴──────────────────────────────────────┤
│ c:chat  s:swarm  x:stop  Tab:panel  j/k:nav  q:quit         │
└─────────────────────────────────────────────────────────────┘
```

**Status Bar** (top right)
- Connection state: `[connected]` / `[disconnected]` / `[connecting...]`
- Current project name

**Footer** (bottom)
- Context-sensitive shortcuts
- Always shows available actions

**Panel Behavior**
- Agents panel: Lists all containers (lead, workers, image-builders)
- Beads panel: Shows bead tree with status (pending, running, completed, blocked)
- Detail panel: Shows info for selected agent OR bead, whichever panel is active

---

## Chat Mode

**Layout**
```
┌─────────────────────────────────────────────────────────────┐
│ Chat: lead                    [connected] project: my-app   │
├─────────────────────────────────┬───────────────────────────┤
│ Conversation                    │ Agent Activity            │
│                                 │                           │
│ You: Help me design a user      │ ▶ Reading lib/user.ex     │
│ authentication system           │ ▶ Reading lib/router.ex   │
│                                 │ ▼ Running mix test        │
│ Lead: I'll help you design      │   12 tests, 0 failures    │
│ that. Let me look at your       │                           │
│ current code structure...       │                           │
│                                 │                           │
│ I see you have a User module.   │                           │
│ Here's what I recommend:        │                           │
│ ...                             │                           │
│                                 │                           │
├─────────────────────────────────┴───────────────────────────┤
│ > Type your message here...                                 │
└─────────────────────────────────────────────────────────────┤
│ Enter:send  Esc:dashboard  ↑/↓:history                      │
└─────────────────────────────────────────────────────────────┘
```

**Left Panel: Conversation**
- Scrollable message history
- `You:` and `Lead:` prefixes
- Auto-scrolls to bottom on new messages

**Right Panel: Agent Activity**
- `▶` Summary line (collapsed)
- `▼` Expanded with details
- Press `Enter` on activity to expand/collapse
- `Tab` to switch focus between conversation and activity

**Input Line**
- Always visible at bottom when in chat mode
- `Enter` sends message
- `↑/↓` recalls previous messages (history)
- `Esc` exits to dashboard (keeps lead running)

**Starting Chat**
- Press `c` from dashboard
- If no lead running: spawns one, then enters chat
- If lead exists: enters chat immediately

---

## Project Selection

**Startup Flow**
```
1. User runs: mix run run_tui.exs [optional-path]
2. If path provided → validate and connect
3. If no path → show project selector
```

**Project Selector Screen**
```
┌─────────────────────────────────────────────────────────────┐
│ Orchestrator TUI                                            │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│  Select a project:                                          │
│                                                             │
│  Recent:                                                    │
│  > /home/user/projects/my-app                               │
│    /home/user/projects/api-server                           │
│    /home/user/projects/frontend                             │
│                                                             │
│  [n] New path...                                            │
│                                                             │
│                                                             │
└─────────────────────────────────────────────────────────────┤
│ j/k:navigate  Enter:select  n:new path  q:quit              │
└─────────────────────────────────────────────────────────────┘
```

**New Path Input**
- Press `n` to type a new path
- Tab-completion if possible (nice-to-have, not required)
- Validates path exists and is a directory
- Adds to recent list on successful connection

**Recent Projects Storage**
```json
// ~/.config/orchestrator/recent.json
{
  "recent": [
    {"path": "/home/user/projects/my-app", "last_opened": "2026-01-13T..."},
    {"path": "/home/user/projects/api-server", "last_opened": "2026-01-12T..."}
  ],
  "max_recent": 10
}
```

**Validation**
- Check path exists
- Check backend is reachable
- Show inline error if either fails, stay on selector

---

## Key Bindings

**Global Keys** (work everywhere)
| Key | Action |
|-----|--------|
| `q` | Quit (with confirmation if agents running) |
| `?` | Show help overlay |

**Dashboard Mode Keys**
| Key | Action |
|-----|--------|
| `Tab` | Cycle panels (agents → beads → detail) |
| `j/k` or `↑/↓` | Navigate within panel |
| `Enter` | Select/expand item in detail |
| `c` | Enter chat mode (starts lead if needed) |
| `s` | Start swarm (spawn workers for ready beads) |
| `x` | Stop selected agent |
| `r` | Refresh beads from disk |

**Chat Mode Keys**
| Key | Action |
|-----|--------|
| `Esc` | Return to dashboard |
| `Tab` | Toggle focus: conversation ↔ activity panel |
| `Enter` | Send message (when input focused) / expand activity (when activity focused) |
| `↑/↓` | Scroll conversation or recall input history |
| `Ctrl+c` | Cancel current agent operation (if running) |

**Project Selector Keys**
| Key | Action |
|-----|--------|
| `j/k` or `↑/↓` | Navigate recent list |
| `Enter` | Select project |
| `n` | Enter new path |
| `q` | Quit |

---

## Data Flow & Backend Integration

**Connection Setup**
```
TUI                         Backend (Phoenix)
 │                               │
 │──── WebSocket connect ───────►│
 │◄─── join "project:{id}" ─────│
 │◄─── initial state (beads, agents) ──│
 │                               │
```

**Real-time Updates**
| Event | Direction | Payload |
|-------|-----------|---------|
| `beads_updated` | Backend → TUI | List of beads with status |
| `agent_spawned` | Backend → TUI | Agent info (id, type, bead) |
| `agent_stopped` | Backend → TUI | Agent id, reason |
| `agent_output` | Backend → TUI | Agent id, output chunk |
| `chat_message` | TUI → Backend | Message text |
| `chat_response` | Backend → TUI | Lead response chunk (streaming) |
| `start_swarm` | TUI → Backend | (no payload) |
| `stop_agent` | TUI → Backend | Agent id |

**State Management**
```elixir
# TUI State additions
%{
  # Connection
  connection_status: :connected | :disconnected | :connecting,
  project_path: String.t(),

  # Chat mode
  mode: :dashboard | :chat,
  conversation: [%{role: :user | :lead, content: String.t()}],
  input_buffer: String.t(),
  input_history: [String.t()],

  # Agent activity
  activity_log: [%{agent_id: String.t(), action: String.t(), detail: String.t(), expanded: boolean()}]
}
```

---

## Error Handling

**Connection Errors**
- Status bar shows `[disconnected]` or `[connecting...]`
- Inline message in detail panel: "Connection lost. Retrying..."
- Auto-reconnect with exponential backoff
- Manual retry: press `R`

**Agent Errors**
- Agent crashes → appears in agents panel as `worker-1 [crashed]`
- Detail panel shows crash reason when selected
- Bead reverts to pending (handled by backend)

**Invalid Project**
- Path doesn't exist → inline error on selector, stay on selector
- No .beads directory → warning but allow connection (empty beads panel)
- Backend unreachable → "Cannot connect to backend at localhost:4000"

**Chat Errors**
- Lead crashes mid-conversation → show error in conversation panel
- "Lead agent stopped unexpectedly. Press `c` to restart."
- Conversation history preserved

**Display Pattern**
```
┌─────────────────────┐
│ [Agents]            │
│ > worker-1 [crashed]│  ← Status shown inline
│   lead [running]    │
└─────────────────────┘

Detail panel when crashed agent selected:
┌─────────────────────────────────┐
│ Agent: worker-1                 │
│ Status: crashed                 │
│ Error: Container OOM killed     │
│                                 │
│ [x] to remove from list         │
└─────────────────────────────────┘
```

---

## User Journeys

**Journey 1: Chat with Lead**
```
Start TUI → Select project → Dashboard → Press 'c' → Chat mode
→ Type message → See response + activity → Esc → Dashboard
```

**Journey 2: Monitor Swarm**
```
Start TUI → Select project → Dashboard → Press 's' → Watch agents
→ Select agent → See detail/activity → Press 'x' to stop
```

**Journey 3: Quick Return**
```
Start TUI with path → Auto-connect → Dashboard (previous project)
```

---

## Files to Create/Modify

- `apps/orchestrator_tui/lib/orchestrator_tui/app.ex` - Add modes, chat, activity
- `apps/orchestrator_tui/lib/orchestrator_tui/screens/project_selector.ex` - New
- `apps/orchestrator_tui/lib/orchestrator_tui/recent_projects.ex` - Storage
- `apps/orchestrator_tui/lib/orchestrator_tui/connection.ex` - Wire up events
- `apps/orchestrator_web/lib/.../channels/project_channel.ex` - Handle events
- `run_tui.exs` - Parse CLI args
