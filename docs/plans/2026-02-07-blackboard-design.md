# Blackboard: Shared Knowledge Store for Parallel Agents

## Problem

Parallel agents waste tokens rediscovering the same project knowledge. Every agent independently figures out the codebase language, architecture patterns, test conventions, where things live, and what tools to use. This burns context window and API cost on work that only needs to happen once. When agents do discover something important mid-flight, sibling agents have no way to benefit from that discovery.

Three symptoms:
- **Duplicate work**: Multiple agents independently research the same codebase patterns.
- **Conflicting decisions**: Agents make incompatible choices because they don't share context about what's already been decided.
- **Missing context**: An agent discovers a constraint or gotcha that other running agents need but can't access.

## Solution

A shared knowledge store scoped per-project with an ephemeral per-run layer. Agents query it on demand via MCP tools. When an agent reads an entry, it subscribes to updates — if another agent modifies that entry, all subscribers get a nudge via the existing steering channel.

## Entry Model

Two entry types:

### Facts

Structured key-value pairs with metadata. Upsertable by key — writing to an existing key replaces it.

```json
{
  "id": "bb-a1b2c3",
  "type": "fact",
  "key": "http_client",
  "value": "Req",
  "category": "dependency",
  "rationale": "Chosen over HTTPoison for streaming support",
  "scope": "project",
  "provenance": {
    "source": "agent:worker-x7y8",
    "run_id": "run-2026-02-07-001",
    "created_at": "2026-02-07T14:30:00Z",
    "updated_at": "2026-02-07T14:30:00Z"
  }
}
```

Categories: `convention`, `architecture`, `dependency`, `tooling`, `gotcha`, `decision`.

### Notes

Longer freeform entries, tagged and searchable. Not keyed — always create new entries, updatable by ID.

```json
{
  "id": "bb-d4e5f6",
  "type": "note",
  "title": "Exponential backoff in adapter pattern",
  "body": "The adapter pattern uses exponential backoff with a 30s ceiling...",
  "tags": ["retry", "adapter", "resilience"],
  "scope": "project",
  "provenance": {
    "source": "agent:worker-a1b2",
    "run_id": "run-2026-02-07-001",
    "created_at": "2026-02-07T15:00:00Z",
    "updated_at": "2026-02-07T15:00:00Z"
  }
}
```

### Provenance

Every entry tracks who created it, when, and during which run. Source values:
- `"agent:<container-id>"` — written by an agent during execution
- `"human"` — written by a user via the web UI
- `"orchestrator"` — written by the orchestrator (future: assessor extraction)

### Scoping

Entries are created at either **project scope** (persistent, visible to all future runs) or **run scope** (ephemeral, visible only to agents in the current run). When a run completes, all run-scoped entries are automatically promoted to project scope: facts upsert by key (most recent wins), notes append.

## Agent-Side Interface: MCP Tools

Agents interact with the blackboard through four MCP tools, discovered automatically by Claude Code on startup:

### `blackboard_search(query, opts)`

Semantic search across all visible entries (project-scope + current run-scope). Returns a list of entry summaries: id, title/key, category/tags, snippet. Supports filtering by category, tags, or scope via `opts`. Does not create subscriptions — results are previews only.

### `blackboard_read(entry_id)`

Fetch the full content of an entry. Creates a subscription — the reading agent will be notified if this entry is updated.

### `blackboard_post(entry)`

Create a new entry. Agent provides: type (fact or note), key/title, value/body, category or tags, scope (project or run). Returns the new entry ID. Posting a fact with an existing key is an implicit update (upsert).

### `blackboard_update(entry_id, changes, summary)`

Update an existing entry. `changes` is the new value/body (full replacement). `summary` is a short description of what changed — this text is included in nudges sent to subscribers. Returns the updated entry.

No delete tool. Entries can be deprecated by updating with a `"deprecated": true` flag. Removal is a human/orchestrator concern.

## Subscription Model

### Read-tracking

When an agent calls `blackboard_read`, the orchestrator records `{entry_id, container_id}` in the Blackboard GenServer's state. This is the subscription.

### Nudge delivery

When an entry is updated, all subscribing agents (except the updater) receive a nudge via `SandboxSupervisor.steer_agent/3`. The nudge is a short message injected into the agent's stdin:

> "Blackboard update: entry 'retry-pattern' was modified — added backoff ceiling at 30s. Use your blackboard_read tool to get the full update if relevant to your current work."

The change summary comes from the `summary` parameter of `blackboard_update`. For implicit updates via `blackboard_post` (fact upsert), the summary is auto-generated: "Fact '{key}' updated by {source}."

### Batching

Nudges are debounced per agent with a 2-second window. If multiple entries change in quick succession, the agent receives one steering message listing all changes, not one per entry.

### Lifecycle

- Subscriptions are created implicitly on `blackboard_read`.
- Scoped to the current run — subscriptions don't persist across runs.
- Cleaned up when the agent's container terminates.
- An agent is not notified of its own changes.
- Nudges to terminated agents are silently dropped.

## Orchestrator-Side Architecture

### Module tree

**`Orchestrator.Blackboard`** — Public API GenServer. One per project, started under `ProjectSupervisor`. Manages entries, subscriptions, and nudge dispatch. State holds the subscription map: `%{entry_id => MapSet.t(container_id)}`.

**`Orchestrator.Blackboard.Entry`** — Data structures. Structs for facts and notes with all fields. ID generation, validation, serialization.

**`Orchestrator.Blackboard.Store`** — File-based persistence. Reads and writes entry JSON files. Manages the search index.

**`Orchestrator.Blackboard.MCP`** — HTTP server (Plug/Bandit) speaking MCP protocol. Exposes the four tools. Routes requests to the Blackboard GenServer. Started by the orchestrator application.

### Persistence layout

```
.ilyk3k/blackboard/
  entries/
    {id}.json
  index.json              # keyword search index (keys, titles, tags, categories)

.ilyk3k/runs/{run-id}/blackboard/
  entries/
    {id}.json
```

One JSON file per entry. `index.json` caches extracted search terms to avoid reading every file on each query.

### Search

v1: keyword matching against keys, titles, tags, categories, and body text. The index file makes this fast for the expected scale (dozens to low hundreds of entries per project). Semantic/vector search is a future upgrade — the MCP tool interface stays identical, only the search implementation changes.

## Transport: Sandbox to Host

Agents in `docker sandbox run` containers need to reach the MCP server on the host. Three options in priority order:

### Option A: TCP (preferred)

MCP server listens on a port (e.g., 4003). Agents connect via `host.docker.internal:4003` or the Docker bridge gateway IP.

### Option B: Unix socket (fallback)

MCP server listens on a Unix socket at a known path. The socket file is volume-mounted into each sandbox via `-v`. No network needed.

### Option C: Stdio proxy (last resort)

A small MCP stdio wrapper shipped into the container proxies to the host over whatever channel works. Most complex, most portable.

**Strategy:** Spike Option A first. If sandbox containers can't reach the host, fall back to Option B. Option C only if both fail.

The MCP server configuration is injected into the agent's Claude Code invocation via `--mcp-config` pointing to a generated JSON file. `PortRunner.build_command/1` already constructs the full command — the blackboard MCP config is added there.

## Write Paths

### Agents (mid-flight)

Agents call `blackboard_post` and `blackboard_update` via MCP tools during execution. Entries are written immediately to disk and visible to sibling agents on their next search/read.

### Humans (anytime)

The web UI provides a blackboard panel for browsing, searching, creating, and editing entries. Calls the `Orchestrator.Blackboard` API directly. Available on the project view and pipeline detail view.

### Orchestrator (future)

After a unit or run completes, an assessor-like process could scan agent output for knowledge worth capturing. The API supports this (source: `"orchestrator"` or `"assessor:unit-id"`) but no automated extraction logic is built in v1.

## Run Lifecycle

1. Run starts. Agents see all project-scoped entries.
2. During execution, agents create entries at run scope or project scope.
3. Run-scoped entries are visible to all agents in the same run.
4. Run completes. All run-scoped entries are promoted to project scope automatically: facts upsert by key (most recent wins), notes append.
5. Run's blackboard directory remains as historical record.

## Build Order

### Phase 1: Transport spike

Verify that `docker sandbox run` containers can reach the host via TCP. If not, test Unix socket mount. This gates everything else.

### Phase 2: Core blackboard

- `Blackboard` GenServer, `Entry` struct, `Store` persistence
- File-based storage under `.ilyk3k/blackboard/`
- Public API: `search/2`, `read/2`, `post/3`, `update/4`
- Keyword search with index
- Start under `ProjectSupervisor`

### Phase 3: MCP server

- HTTP endpoint speaking MCP protocol, exposing the four tools
- MCP config JSON generation for agent startup
- `PortRunner.build_command/1` updated to inject `--mcp-config`

### Phase 4: Subscriptions and nudges

- Read-tracking in Blackboard GenServer state
- Update notifications via `SandboxSupervisor.steer_agent/3`
- Debounce batching (2-second window)

### Phase 5: Run lifecycle

- Run-scoped storage under `.ilyk3k/runs/{run-id}/blackboard/`
- Auto-promotion to project scope on run completion
- Fact upsert, note append on promotion

### Phase 6: Web UI

- Blackboard panel component for project/pipeline views
- Browse, search, create, edit entries
- View run-scoped entries during active runs
