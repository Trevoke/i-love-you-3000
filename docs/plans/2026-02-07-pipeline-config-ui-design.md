# Pipeline Configuration UI Redesign

**Goal:** Reorganize the project dashboard into a tabbed layout so that pipeline definition, agent configs, skills, and run history are each one click away, with a split-view pipeline editor as the primary surface.

**Problem:** After creating a project, the configuration experience is disorienting. The DAG editor is a modal. Agent configs are buried two clicks deep under Settings. Skills are invisible until you're editing an agent. There's no single view that shows what a pipeline does. The information hierarchy doesn't match how users think about pipelines.

**Approach:** Flatten the navigation into five tabs on the project dashboard. Promote the DAG editor from a modal to a full split-view tab. Promote agents and skills from nested settings pages to top-level tabs. Move the run history list to its own tab. Add cross-links between tabs so you can follow relationships (node → agent → skills) without guessing.

---

## Navigation

The project dashboard at `/projects/{name}` gets a top-level tab bar:

```
[ Pipeline ]  [ Agents ]  [ Skills ]  [ Runs ]  [ Settings ]
```

**Routes:**
- `/projects/{name}/pipeline` — Pipeline tab (default landing)
- `/projects/{name}/agents` — Agents tab
- `/projects/{name}/skills` — Skills tab
- `/projects/{name}/runs` — Runs tab
- `/projects/{name}/settings` — Settings tab

The tab bar is rendered by a shared layout component. The project name is always visible in the header. Tab switches are live navigations (no full page reload).

**Removed routes:**
- `/projects/{name}/settings/agents` — promoted to `/projects/{name}/agents`

**Removed UI patterns:**
- DAG editor modal — replaced by Pipeline tab
- Pipeline list as default landing — moved to Runs tab

---

## Pipeline Tab (Split View)

The primary editing surface. Two-panel layout:

```
┌─────────────────────────────┬──────────────────────────────┐
│                             │                              │
│   Pipeline DAG              │   Node Detail / Agent Config │
│                             │                              │
│   [write-plan] ──→          │   Node: implement            │
│   [prep-image] ──→          │   Agent: implement           │
│   [create-beads] ──→        │   Type: worker               │
│   ═══ FAN OUT ═══           │                              │
│     [setup-worktree] ──→    │   System Prompt:             │
│     [implement] ──→  ←sel   │   ┌────────────────────────┐ │
│     [code-review] ──→       │   │ You implement work...  │ │
│     [finish-branch] ──→     │   └────────────────────────┘ │
│   ═══ FAN IN ════           │                              │
│   [cleanup-worktree] ──→    │   Skills: ☑ TDD  ☐ review   │
│   [pipeline-complete]       │                              │
│                             │   On Failure: [textarea]     │
│   [+ Add Node]              │                              │
│                             │   [Save]                     │
└─────────────────────────────┴──────────────────────────────┘
```

### Left Panel: DAG Structure

Vertical list of nodes with visual indicators for edges, fan-out/fan-in markers, and flow direction. Each node shows:
- Node name
- Agent config name (if different from node name)
- Type icon (lead / worker / image_builder)

Clicking a node selects it (highlighted border).

Controls at the bottom: **Add Node**, **Add Fan-Out**, **Add Fan-In**, **Delete Selected**. Reordering via drag or up/down buttons.

### Right Panel: Node Detail

Updates when a node is selected. Two sections stacked vertically:

**Node properties** (top):
- Name (text input)
- Description (text input)
- Agent config (dropdown of available agents, or "Create new...")
- Node-specific prompt override (optional textarea — appended to agent's system prompt for this node only)

**Agent config** (below, when an agent is assigned):
- Header with agent name and a note: "Shared config — also used by: code-review"
- Type (dropdown: lead / worker / image_builder)
- System prompt (textarea)
- Skills (checkboxes for all available skills)
- Requires approval (checkbox)
- On failure prompt (optional textarea)
- Save button

**When nothing is selected:** Pipeline summary — total nodes, fan-out regions, which agents are used, "Select a node to edit" message.

**Save behavior:** Node properties (name, description, agent assignment) save on blur/change. Agent config changes require clicking Save, since they affect a shared resource.

---

## Agents Tab

Management view for all agent configs in the project (`.ilyk3k/agents/`).

**Layout:** List/card view. Each card shows:
- Agent name
- Type badge (lead / worker / image_builder)
- First line or two of system prompt (truncated)
- Skill count
- Usage: which pipeline nodes reference this agent ("Used by: implement, code-review" or "Not used in pipeline")

**Clicking a card** expands it with the full editable form — same fields as the Pipeline tab's right panel.

**Actions:**
- **Create Agent** — button at top, blank form
- **Delete Agent** — per card, warns if referenced by pipeline nodes
- **Duplicate Agent** — copy existing config as starting point

The Agents tab is the inventory view. The Pipeline tab shows agents in context of their nodes. The Agents tab shows all agents, including unused ones.

---

## Skills Tab

Browser and editor for the skill library (`.ilyk3k/skills/`).

**Layout:** List of all skills. Each entry shows:
- Skill name
- Description (from SKILL.md frontmatter)
- Usage: which agents reference this skill ("Used by: implement, code-review" or "Not used")

**Clicking a skill** expands to show the full SKILL.md content rendered as markdown.

**Actions:**
- **Create Skill** — editor for new SKILL.md (name, description frontmatter, markdown body)
- **Edit Skill** — edit markdown inline
- **Delete Skill** — warns if any agents reference it

No skill-to-agent assignment here. That happens on the Agents tab or Pipeline tab's agent config panel. The Skills tab manages the skill definitions only.

---

## Runs Tab

Absorbs the current dashboard content — pipeline run history.

Each run shows:
- Timestamp
- Status (running / completed / failed / stopped)
- Design document
- Summary (nodes completed / failed)

Clicking a run navigates to `/projects/{name}/runs/{id}` — the existing pipeline detail view (real-time monitoring, agent panels, chat). That page is unchanged.

**Launch Pipeline** button at the top opens the pipeline starter modal (pick design doc, confirm, go). This is the only modal remaining in the design.

---

## Settings Tab

Project-level configuration that doesn't belong elsewhere:
- Max workers (1-10)
- Future: default model, Docker image override

Minimal. Most "settings" have been promoted to their own tabs.

---

## Cross-Linking

Tabs reference each other with navigational links:

- **Pipeline tab** → agent name links navigate to Agents tab with that agent highlighted
- **Agents tab** → "used by node X" links navigate to Pipeline tab with that node selected
- **Skills tab** → "used by agent Y" links navigate to Agents tab with that agent highlighted

These are live navigation links that switch tabs and scroll to the target.

---

## What's Unchanged

- **Pipeline detail view** (`/runs/{id}`) — monitoring, chat, agent panels stay the same
- **File formats** — `dag.json`, `agents/*.json`, `skills/*/SKILL.md` unchanged
- **Seeding** — same seed files, same auto-seed on first project access
- **Pipeline starter** — stays as a modal, launched from Runs tab
- **Data model** — no schema or persistence changes

---

## Implementation Scope

This is primarily a UI reorganization. The LiveView components already exist — they need to be extracted from their current locations (modal, nested settings page) and re-mounted as tab content within a shared layout. Key work:

1. Create a shared project layout component with tab bar
2. Extract DAG editor from modal into Pipeline tab with split-view
3. Move agents page from `/settings/agents` to `/agents`
4. Create new Skills tab (skill list + markdown viewer/editor)
5. Move pipeline list content to Runs tab
6. Add cross-link navigation between tabs
7. Update routes and remove old routes
8. Clean up removed components (DAG editor modal wrapper, settings nesting)
