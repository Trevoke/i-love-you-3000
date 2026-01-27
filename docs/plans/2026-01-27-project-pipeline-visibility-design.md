# Project Pipeline Visibility Design

## Overview

Replace the current single-pipeline dashboard with a project landing page that shows all design docs and their pipeline runs. Selecting a pipeline opens the detailed view (pipeline progress + activity log + agent panel).

## Goals

1. See all design docs for a project at a glance
2. See all pipeline runs per design doc with status and progress
3. Track which commit SHA each pipeline ran against
4. Start new pipelines directly from the list
5. Navigate to detailed pipeline view for monitoring and interaction

## Routes

| Route | View | Purpose |
|-------|------|---------|
| `/projects/:name` | Pipeline List | Design docs with their runs |
| `/projects/:name/runs/:run_id` | Pipeline Detail | Current dashboard UI |

## Data Model

### graph.json additions

```json
{
  "id": "run-25c05f5fe8111214",
  "template_source": "docs/plans/2026-01-24-narrative-continuity-design.md",
  "commit_sha": "a1b2c3d4e5f6789...",
  "started_at": "2026-01-26T19:45:32.482654Z",
  ...
}
```

**New field:** `commit_sha` - captured via `git rev-parse HEAD` at pipeline start.

### Discovery

**Design docs:** Scan `docs/plans/*-design.md` in project directory.

**Pipeline runs:** Scan `.i-love-you-3000/runs/*/graph.json`, group by `template_source`.

## List View Layout

```
┌─────────────────────────────────────────────────────────┐
│ Orchestrator | game.el                       [Settings] │
├─────────────────────────────────────────────────────────┤
│                                                         │
│ ▼ narrative-continuity-design.md              [Run ▶]   │
│   ┌─────────────────────────────────────────────────┐   │
│   │ ● run-25c05f5f  a1b2c3d  2h ago   Running 3/7   │   │
│   │ ○ run-d0594bee  f8e9d0c  5h ago   Failed  2/7   │   │
│   │ ○ run-b62b2aed  c4d5e6f  8h ago   Done    7/7   │   │
│   └─────────────────────────────────────────────────┘   │
│                                                         │
│ ▶ orchestrator-design.md                      [Run ▶]   │
│                                                         │
│ ▶ web-ui-design.md                            [Run ▶]   │
│   (no runs)                                             │
│                                                         │
└─────────────────────────────────────────────────────────┘
```

### Pipeline Run Row

Each run displays:
- **Status dot:** Blue (running), green (done), red (failed), gray (pending)
- **Run ID:** Short form, e.g., `run-25c05f5f`
- **Commit SHA:** Short form, e.g., `a1b2c3d`
- **Timestamp:** Relative, e.g., `2h ago`
- **Progress:** `Running 3/7` or `Done 7/7`

### Sorting

1. **Docs with running pipelines** - expanded, sorted to top
2. **Docs with recent runs (24h)** - expanded, below running
3. **Other docs** - collapsed, sorted by most recent run timestamp
4. **Within each doc** - runs sorted newest-first

### Actions

- **Click run row:** Navigate to detail view
- **Click [Run ▶]:** Start new pipeline for that doc, navigate to its detail view

## Detail View

Route: `/projects/:name/runs/:run_id`

### Header

```
← Back to pipelines | run-25c05f5f | narrative-continuity-design.md | a1b2c3d
```

### Content

The current dashboard UI:
- Pipeline progress panel (left)
- Activity log (right)
- Agent detail panel (slide-out on node click)
- Chat panel (when needed)

## Real-Time Updates

### List View

- Subscribe to `pipeline:#{project_name}` PubSub topic
- Update status/progress when pipeline events arrive
- New runs appear when started from any source

### Detail View

- Same subscriptions as current dashboard
- Activity log streams in real-time
- Agent panel updates on selection

## Persistence

### Persisted (survives refresh)

| Data | Location |
|------|----------|
| Pipeline status, nodes, outputs | `graph.json` |
| Design doc path | `graph.json` (`template_source`) |
| Commit SHA | `graph.json` (`commit_sha`) - NEW |
| Timestamps | `graph.json` |
| Container messages | Store |

### Ephemeral

- Accordion expanded/collapsed state (rebuilds from sorting rules)
- Agent panel open/closed state

## Implementation Components

### New/Modified Files

| File | Change |
|------|--------|
| `pipeline_executor.ex` | Capture `commit_sha` at pipeline start |
| `execution_graph.ex` | Add `commit_sha` field to struct |
| `dashboard_live.ex` | Rename to `pipeline_list_live.ex`, implement list view |
| `pipeline_detail_live.ex` | New file, extract current dashboard detail view |
| `router.ex` | Add `/projects/:name/runs/:run_id` route |

### Shared Components (unchanged)

- `PipelineProgress` - used by detail view
- `AgentDetailPanel` - used by detail view
- `ChatPanel` - used by detail view
- `ActivityFormatter` - used by detail view

## Out of Scope

- Filtering/search pipelines
- Deleting old runs from UI
- Comparing runs side-by-side
- Design doc editing from UI
- Cost tracking in list view (show in detail only)
