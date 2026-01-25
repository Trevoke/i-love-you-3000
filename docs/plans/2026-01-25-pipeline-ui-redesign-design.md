# Pipeline UI Redesign - Design

**Goal:** Rework the pipeline UI to reduce noise, surface failures clearly, and allow users to redirect stuck agents.

**Current Problems:**
- Activity log is a firehose of every message from every agent
- Failures surface but user can't interact/redirect
- No clear visual indication of pipeline state on DAG nodes

---

## Activity Log Redesign

### Current
Every message from every agent: tool calls, results, assistant text, etc.

### New
Focused milestone stream with expandable detail.

### Header
When a pipeline is running, the activity panel shows a header:

```
┌─────────────────────────────────────────────────┐
│ narrative-continuity-design.md          $2.34  │
├─────────────────────────────────────────────────┤
│ [milestone stream...]                           │
```

- **Title:** Links to the design doc that started the run
- **Cost:** Aggregate cost across all agents in the run (updates live)

### Empty State
When no pipeline is running, the activity log shows "No activity yet" (current behavior).

### Structure
```
[timestamp] [agent-id] [milestone-type] [message]
```

### Milestone Types That Surface
- **Started** - Agent begins work (with DAG node name)
- **Write/Edit** - File modifications (shows filename)
- **Error** - Any error (red, clickable)
- **Completed** - Finish with turns + cost summary

All other messages (Read, Grep, assistant thinking, tool results) are hidden - only visible in the full chat panel.

### During Fan-out
Workers are grouped under a collapsible section:

```
Workers (3 active, 2 pending)
  ├─ [bd-001] ● Working...
  ├─ [bd-002] ● Working...
  └─ [bd-003] ✓ Completed - 8 turns - $0.32
```

### Visual Treatment
- Active agents show animated spinner (●)
- Errors show in red with ⚠ icon
- Completed shows checkmark (✓)
- Entire row is clickable to open detail panel

---

## Agent Detail Panel

### Trigger
Click on: spinner row, error row, or DAG node.

### Location
Right side slide-out panel (same pattern as existing lead chat).

### Layout
```
┌─────────────────────────────────────┐
│ prep-image (agent-9df67884)     [X] │
│ Status: Failed                      │
├─────────────────────────────────────┤
│                                     │
│  [Full chat history scrollable]     │
│                                     │
│  User: ...                          │
│  Assistant: The bd CLI is not...    │
│  Tool: Bash (which bd)              │
│  Result: command not found          │
│  Assistant: Following Missing...    │
│  Tool: Write (create-beads.json)    │
│                                     │
├─────────────────────────────────────┤
│ ┌─────────────────────────────┐     │
│ │ Send correction...          │ [→] │
│ └─────────────────────────────┘     │
│                                     │
│ [Retry Node]                        │
└─────────────────────────────────────┘
```

### Key Elements
- **Header:** DAG node name + agent ID + status
- **Chat history:** Scrollable, same format as lead chat
- **Correction input:** Enabled when agent is stopped/failed
- **Retry Node button:** Restarts node from scratch

### Behavior
- Panel works for **all node states** (pending, running, completed, failed)
- For completed nodes: view-only (no correction input, no retry)
- For failed/stopped nodes: correction input enabled
- Sending a correction **resumes the same session** (not a new agent)
- Correction message is prefixed with failure context so agent knows what went wrong
- After sending, input disables until agent stops again
- Panel can stay open while agent works (updates live)

### Resuming Crashed/Orphaned Runs
If a pipeline crashes mid-run (e.g., PipelineExecutor dies), the agent may still be stopped but resumable. Opening the detail panel and sending a correction will resume the session, effectively unsticking the orphaned run.

---

## DAG Node Visualization

### Node States and Colors

| State | Color | Icon/Indicator |
|-------|-------|----------------|
| Pending | Gray | ○ (empty circle) |
| Running | Blue | ● (animated pulse) |
| Completed | Green | ✓ (checkmark) |
| Failed | Red | ⚠ (warning) |
| Rebuilding | Yellow | ↻ (refresh) |

### Interaction
- All nodes are clickable
- Click opens the agent detail panel for that node
- If node hasn't run yet, panel shows "Not started" with agent config info
- Hover shows tooltip: "prep-image - Running (agent-9df67884)"

### Edge Visualization
- Completed edges: solid green
- Pending edges: dashed gray
- Current edge (into running node): animated/pulsing

---

## Fan-out Node Handling

### Visual Treatment
The node shows aggregate progress:

```
┌─────────────────┐
│     worker      │
│   ●●●○○ 3/5    │
│    $1.24        │
└─────────────────┘
```

### Elements
- Mini progress dots: ● completed, ○ pending, (animated) running
- Fraction: "3/5" completed count
- Running cost total across all workers

### Color Logic
- **Blue (running):** any workers still active
- **Green (completed):** all workers finished successfully
- **Red (failed):** any worker failed (shows "2/5 ⚠" for partial failure)
- **Yellow (rebuilding):** if a worker triggered rebuild

### Click Behavior
Opens detail panel with worker list view:

```
┌─────────────────────────────────────┐
│ worker (5 beads)                [X] │
├─────────────────────────────────────┤
│ ✓ bd-001  8 turns  $0.32   [View]  │
│ ✓ bd-002  6 turns  $0.28   [View]  │
│ ● bd-003  Working...       [View]  │
│ ⚠ bd-004  Failed           [View]  │
│ ○ bd-005  Pending                   │
├─────────────────────────────────────┤
│ Total: $0.92                        │
│ [Retry Failed]                      │
└─────────────────────────────────────┘
```

Clicking [View] on a specific bead opens its individual chat.

---

## Correction Flow

### When an Agent Fails

1. **Activity log** shows red error row: `[prep-image] ⚠ Error: missing tool 'bd'`
2. **DAG node** turns red with ⚠ icon
3. **Pipeline pauses** - doesn't auto-advance to next node

### User Opens Detail Panel

1. Sees full chat history showing what the agent tried
2. Input field is enabled with placeholder: "Send correction..."
3. "Retry Node" button available

### Sending a Correction

1. User types correction message (e.g., "The beads CLI is installed as 'beads' not 'bd'")
2. Clicks send (or Enter)
3. System sends message to agent with failure context prepended:
   ```
   [Previous attempt failed. User correction follows.]

   The beads CLI is installed as 'beads' not 'bd'
   ```
4. Agent **resumes same session** with that message injected as user input
5. Input disables, spinner shows agent working
6. Panel updates live with new messages
7. If agent succeeds → pipeline continues to next node
8. If agent fails again → back to correction-available state

### Retry Node (Alternative)
- Stops current agent (if still running)
- Clears the node's output file
- Restarts the node fresh with original prompt
- Useful when correction isn't enough

---

## Implementation Notes

### Files to Modify
- `dashboard_live.ex` - Main layout, panel mounting
- `activity_formatter.ex` - Filter to milestone events only
- `components/pipeline_progress.ex` - DAG node colors/interaction
- `components/chat_panel.ex` - Extend for pipeline agents (or new component)

### New Components Needed
- `AgentDetailPanel` - Slide-out for pipeline agent chat + correction
- `WorkerListPanel` - Fan-out worker list view

### Backend Support Needed
- Endpoint to send correction message to stopped agent (resumes session via `--resume`)
- Endpoint to retry a failed node (fresh start, clears output file)
- Track which agent ran which node (for panel lookup)
- Aggregate cost tracking per pipeline run
- Store agent chat history for completed agents (already in Container store)
