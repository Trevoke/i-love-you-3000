# Orchestrator Web UI Design

## Goal

Build a Phoenix LiveView web UI for the orchestrator that allows users to:
- Select and manage projects
- View real-time execution progress
- Edit the skill DAG (pipeline of skills for Claude agents)
- Chat with a lead agent to trigger work

## Architecture

### Tech Stack

- **Phoenix LiveView** - Server-rendered real-time UI
- **Sortable.js** - Drag-drop for DAG editor (via LiveView JS hook)
- **Existing WebSocket channels** - `project_channel`, `agent_channel` for real-time updates
- **File-based storage** - Skills and DAG config stored in project directory

### Page Structure

```
/                           → Project picker (landing page)
/projects/:project_name     → Dashboard for specific project
```

Project name maps to path via projects base path config (`~/src/projects/:project_name`).

### LiveView Modules

```
lib/orchestrator_web_web/live/
├── project_picker_live.ex    # Landing page with recent projects
├── dashboard_live.ex         # Main dashboard (DAG + activity)
├── components/
│   ├── dag_editor.ex         # Drag-drop skill list
│   ├── activity_feed.ex      # Real-time event stream
│   ├── chat_panel.ex         # Slide-out chat
│   └── skill_editor.ex       # Markdown editor modal
```

### Real-time Flow

- LiveView subscribes to `"sandbox:<project_id>"` PubSub topic
- Agent events push to activity feed
- DAG progress updates based on agent lifecycle events

---

## Data Model

### File Structure

```
<project>/
└── .orchestrator/
    ├── dag.json              # DAG structure (template)
    └── skills/
        ├── brainstorming.md
        ├── write-plan.md
        ├── create-beads.md
        ├── subagent-dev.md
        ├── code-review.md
        └── finish-dev.md
```

### dag.json Format

```json
{
  "nodes": [
    {"id": "brainstorming", "skill": "brainstorming.md"},
    {"id": "write-plan", "skill": "write-plan.md"},
    {"id": "create-beads", "skill": "create-beads.md"},
    {"id": "subagent-dev", "skill": "subagent-dev.md"},
    {"id": "code-review", "skill": "code-review.md"},
    {"id": "finish-dev", "skill": "finish-dev.md"}
  ],
  "edges": [
    {"from": "brainstorming", "to": "write-plan"},
    {"from": "write-plan", "to": "create-beads"},
    {"from": "create-beads", "to": "subagent-dev", "fan_out": true},
    {"from": "subagent-dev", "to": "code-review"},
    {"from": "code-review", "to": "finish-dev"},
    {"from": "finish-dev", "to": null, "fan_in": true}
  ]
}
```

### Skill Markdown Format

Follows superpowers convention:

```markdown
---
name: Brainstorming
description: Write design document from idea
---

# Brainstorming

[skill content here...]
```

### DAG vs Execution State

- **dag.json** is a template - defines the pipeline structure
- **Execution state** is runtime-only (in-memory via SandboxSupervisor)
- Editing the DAG does not affect work in progress
- Changes only apply to future runs

---

## UI Screens

### Project Picker (Landing Page)

```
┌─────────────────────────────────────────────────────────────────┐
│                                                                 │
│                      Orchestrator                               │
│                                                                 │
│  ┌─ Recent Projects ──────────────────────────────────────────┐ │
│  │                                                             │ │
│  │   📁 i-love-you-3000                              2h ago   │ │
│  │   📁 my-saas-app                                  1d ago   │ │
│  │   📁 side-project                                 3d ago   │ │
│  │                                                             │ │
│  └─────────────────────────────────────────────────────────────┘ │
│                                                                 │
│  ┌─ Open Project ─────────────────────────────────────────────┐ │
│  │                                                             │ │
│  │   Path: ~/src/projects/[____________] [Open]               │ │
│  │                                                             │ │
│  └─────────────────────────────────────────────────────────────┘ │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

**Behavior:**
- Recent projects from `~/.config/orchestrator/recent.json`
- Click project → navigates to `/projects/:project_name`
- "Open Project" input for projects not in recent list
- Selecting a project updates recent list

### Dashboard

```
┌─────────────────────────────────────────────────────────────────┐
│  [Logo] Orchestrator    │ project-name ▼ │            [Chat 💬] │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  ┌─ DAG Progress ─────────────────────────────────────────────┐ │
│  │                                                             │ │
│  │  ✓ Brainstorming  →  ✓ Write Plan  →  ● Create Beads       │ │
│  │                                                             │ │
│  │  ⑂ FAN OUT                                                  │ │
│  │  ├─ ○ Bead 1: Subagent Dev → Code Review → Finish          │ │
│  │  ├─ ○ Bead 2: Subagent Dev → Code Review → Finish          │ │
│  │  └─ ● Bead 3: Subagent Dev → ...                           │ │
│  │  ⑀ FAN IN                                                   │ │
│  │                                                             │ │
│  └─────────────────────────────────────────────────────────────┘ │
│                                                                 │
│  ┌─ Activity Feed ────────────────────────────────────────────┐ │
│  │  12:34:56  [bead-3]  Tool: Read file src/app.ex            │ │
│  │  12:34:52  [bead-3]  Assistant: Looking at the structure...│ │
│  │  12:34:48  [bead-2]  ✓ Code review passed                  │ │
│  │  12:34:45  [bead-2]  Tool: Bash "mix test"                 │ │
│  │  ...                                                        │ │
│  └─────────────────────────────────────────────────────────────┘ │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

**Status indicators:**
- `✓` Complete
- `●` In progress
- `○` Pending
- `✗` Failed

**Interactions:**
- Click bead/skill in DAG Progress → Activity feed filters to that item
- Click [Chat 💬] → Slide-out panel opens from right
- Project dropdown → Switch projects or return to picker

### DAG Editor

Accessed via "Edit Pipeline" button on dashboard:

```
┌─ Edit Pipeline ──────────────────────────────────────┐
│                                                      │
│  [+ Add Skill]  [+ Add Fan-Out]  [+ Add Fan-In]     │
│                                                      │
│  ┌────────────────────────────────────────────────┐ │
│  │ ≡ Brainstorming                         [✎] [🗑]│ │
│  │   Write design document from idea              │ │
│  ├────────────────────────────────────────────────┤ │
│  │ ≡ Write Implementation Plan             [✎] [🗑]│ │
│  │   Create detailed plan from design             │ │
│  ├────────────────────────────────────────────────┤ │
│  │ ≡ Create Beads                          [✎] [🗑]│ │
│  │   Break plan into parallelizable units         │ │
│  ├───────────── ⑂ FAN OUT ─────────────── [🗑] ───┤ │
│  │ ≡ Subagent Development                  [✎] [🗑]│ │
│  │   Execute bead with TDD                        │ │
│  ├────────────────────────────────────────────────┤ │
│  │ ≡ Code Review                           [✎] [🗑]│ │
│  │   Review implementation                        │ │
│  ├────────────────────────────────────────────────┤ │
│  │ ≡ Finish Development                    [✎] [🗑]│ │
│  │   Complete branch                              │ │
│  ├───────────── ⑀ FAN IN ──────────────── [🗑] ───┤ │
│  └────────────────────────────────────────────────┘ │
│                                                      │
│  [Cancel]                              [Save Changes]│
└──────────────────────────────────────────────────────┘
```

**Interactions:**
- `≡` Drag handle - reorder via Sortable.js hook
- `[✎]` Edit - opens skill editor modal (markdown)
- `[🗑]` Delete - removes skill or fan marker
- `[+ Add Skill]` - Creates new skill file, adds to list
- `[+ Add Fan-Out/In]` - Inserts separator row
- `[Save Changes]` - Writes dag.json and skill files

**Validation:**
- Fan-out must have matching fan-in below it
- At least one skill between fan-out and fan-in
- Warn on unbalanced fan-out/fan-in

### Chat Slide-Out Panel

```
                                    ┌─────────────────────────────┐
                                    │ Chat with Lead        [✕]  │
                                    ├─────────────────────────────┤
                                    │                             │
                                    │  You: Can you start         │
                                    │  brainstorming a user       │
                                    │  auth system?               │
                                    │                             │
                                    │  Lead: I'll use the         │
                                    │  brainstorming skill to     │
                                    │  explore this. First...     │
                                    │                             │
                                    │  Lead: What auth method     │
                                    │  do you prefer?             │
                                    │  1. OAuth                   │
                                    │  2. JWT                     │
                                    │                             │
                                    ├─────────────────────────────┤
                                    │ > Type a message...    [⏎] │
                                    └─────────────────────────────┘
```

**Behavior:**
- Opens from right edge, ~400px wide
- Dashboard remains visible and updating
- Messages stream via existing `project_channel`
- Input sends to lead agent (spawns if not running)
- `[✕]` closes panel, history preserved in LiveView state
- Re-opening shows conversation history

**Message types:**
- User messages (right-aligned, highlighted)
- Lead responses (left-aligned)
- System messages (centered, muted)

---

## Seeded DAG (Superpowers-based)

The default pipeline based on obra's superpowers:

```
Brainstorming
    ↓
Write Implementation Plan
    ↓
Create Beads (breaks plan into parallel units)
    ↓
⑂ FAN OUT
    ↓
Subagent Development (runs per bead)
    ↓
Code Review (runs per bead)
    ↓
Finish Development (runs per bead)
    ↓
⑀ FAN IN
```

Skills to seed:
1. **brainstorming** - Write design document from idea (from superpowers)
2. **write-plan** - Create implementation plan from design (from superpowers)
3. **create-beads** - Break plan into parallelizable bead units (new)
4. **subagent-dev** - Execute bead with TDD (from superpowers)
5. **code-review** - Review implementation (from superpowers)
6. **finish-dev** - Complete development branch (from superpowers)

---

## Implementation Notes

### No Authentication

Single-player application - no auth required. All endpoints are open.

### File Watching

Skills are file-based and editable at runtime. Options:
- Reload skill content on each use (simple, no caching issues)
- Optional: FileSystem watcher for live UI updates

### Existing Infrastructure

Reuses:
- `OrchestratorWeb.PubSub` for real-time events
- `project_channel` for agent communication
- `Orchestrator.SandboxSupervisor` for agent lifecycle
- `~/.config/orchestrator/recent.json` for recent projects

### CSS/Styling

Use Tailwind CSS (standard Phoenix setup) for styling. Keep it minimal and functional.
