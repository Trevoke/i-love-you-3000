# Agent Configurations Design

## Overview

User-configurable agent configurations that define what an agent can do: skills, system prompt, and type. These configs are referenced by DAG nodes to determine which agent runs each step.

## Data Model

### Agent Config Schema

Stored as JSON files in `~/.i-love-you-3000/agents/<name>.json`:

```json
{
  "name": "lead-default",
  "type": "lead",
  "system_prompt": "You are a lead agent helping users plan and execute software projects...",
  "skills": ["brainstorming", "writing-plans"]
}
```

### Field Definitions

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | yes | Unique identifier, used as filename. Alphanumeric + hyphens. |
| `type` | enum | yes | `"lead"` \| `"worker"` \| `"image_builder"` |
| `system_prompt` | string | no | Custom instructions appended to Claude's default system prompt |
| `skills` | string[] | no | List of skill directory names to mount into container |

### DAG Node Reference

DAG nodes reference agent configs by name:

```json
{
  "id": "intake",
  "agent_config": "lead-default",
  ...
}
```

## Directory Structure

Converging all orchestrator data on `.i-love-you-3000`:

### Global (orchestrator-level)

```
~/.i-love-you-3000/
  agents/
    lead-default.json
    frontend-lead.json
  skills/
    brainstorming/SKILL.md
    writing-plans/SKILL.md
```

### Per-project

```
<project>/.i-love-you-3000/
  dag.json
  state.dets
  skills/           (future: project-specific skills)
```

## Runtime Behavior

When spawning an agent:

1. DAG node triggers with `agent_config` name
2. Load config from `~/.i-love-you-3000/agents/<name>.json`
3. Resolve skills: for each skill name, locate `~/.i-love-you-3000/skills/<skill>/`
4. Mount skills into container at `~/.claude/skills/<skill>/:ro` so Claude Code discovers them natively
5. Pass `--append-system-prompt <prompt>` to Claude CLI with the agent's system prompt
6. Spawn container with volumes and prompt

### Volume Mounts

```
~/.i-love-you-3000/skills/brainstorming/ → ~/.claude/skills/brainstorming/:ro
~/.i-love-you-3000/skills/writing-plans/ → ~/.claude/skills/writing-plans/:ro
```

Skills mounted read-only. Container maintains its own writable `~/.claude/` for conversation state.

### System Prompt Injection

Uses Claude Code's `--append-system-prompt` flag to add agent-specific instructions while preserving Claude Code's default system prompt.

## Settings UI

### Route

`/settings/agents`

### List View

- Table/cards showing all agent configs
- Columns: Name, Type, Skills (count or list), Actions (edit/delete)
- "New Agent" button

### Create/Edit Form

- **Name**: text input, becomes filename
- **Type**: dropdown (lead / worker / image_builder)
- **System Prompt**: textarea
- **Skills**: multi-select from available skills in `~/.i-love-you-3000/skills/`

### Validation

- Name: required, alphanumeric + hyphens, unique
- Type: required
- Skills: optional (can be empty)
- System prompt: optional (can be empty)

## Implementation

### New Code

1. **AgentConfig module** (`apps/orchestrator/lib/orchestrator/agent_config.ex`)
   - Schema struct: name, type, system_prompt, skills
   - CRUD: `load/1`, `save/1`, `list/0`, `delete/1`
   - Reads/writes JSON to `~/.i-love-you-3000/agents/`

2. **Settings LiveView** (`apps/orchestrator_web/lib/orchestrator_web_web/live/settings/agents_live.ex`)
   - List all agent configs
   - Create/edit form with validation
   - Delete with confirmation
   - Skills multi-select populated from `~/.i-love-you-3000/skills/`

3. **Update SandboxSupervisor** (`apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`)
   - Accept `agent_config` name in spawn opts
   - Load config, resolve skills, build volume mounts
   - Pass system_prompt to runner

4. **Update PortRunner** (`apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex`)
   - Add `system_prompt` option to `build_command/1`
   - Append `--append-system-prompt` to claude args when present

### Code to Refactor

Converge on `.i-love-you-3000` directory:

| File | Change |
|------|--------|
| `skills.ex:10` | `.orchestrator/skills` → `.i-love-you-3000/skills` |
| `seeder.ex:19,54` | `.orchestrator` → `.i-love-you-3000` |
| `dag.ex:20` | `.orchestrator` → `.i-love-you-3000` |

### Migration

Move existing skills from orchestrator project:
```bash
mkdir -p ~/.i-love-you-3000/skills
mv <orchestrator>/.claude/skills/* ~/.i-love-you-3000/skills/
```

## Future Considerations

- Per-project agent configs (when DAG becomes per-project)
- Per-project skills directory
- Model selection per agent
- Docker template per agent
- Tool allowlists/blocklists
