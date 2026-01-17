# Unified Config Design: Agents, Skills, and Pipeline

## Overview

Clean separation of three configuration layers: skills (what's available), agent configs (what an agent can do), and DAG nodes (what task to run).

## Data Model

### GlobalSkills

Registry of available Claude Code skills. No config file — just directories with SKILL.md.

```
~/.i-love-you-3000/skills/
├── brainstorming/SKILL.md
└── writing-plans/SKILL.md
```

### AgentConfig

Defines an agent's capabilities: persona and skills.

```json
// ~/.i-love-you-3000/agents/lead-default.json
{
  "name": "lead-default",
  "type": "lead",
  "system_prompt": "You are a lead agent helping users plan software projects.",
  "skills": ["brainstorming", "writing-plans"]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `name` | string | Unique identifier |
| `type` | enum | `lead` \| `worker` \| `image_builder` |
| `system_prompt` | string | Appended to Claude's default system prompt |
| `skills` | string[] | Claude Code skill names to mount |

### DAG Node

A step in the project pipeline. References an agent config and provides task instructions.

```json
// <project>/.i-love-you-3000/dag.json
{
  "nodes": [
    {
      "id": "intake",
      "name": "Intake",
      "description": "Gather requirements",
      "agent_config": "lead-default",
      "prompt": "Read the user's request and ask clarifying questions."
    }
  ],
  "edges": [...]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `id` | string | Unique node identifier |
| `name` | string | Display name |
| `description` | string | Display description |
| `agent_config` | string? | AgentConfig name (optional) |
| `prompt` | string? | Task instruction for the agent (optional) |

## Runtime Flow

When a DAG node triggers:

1. **Load agent config** — If `agent_config` specified, load from `~/.i-love-you-3000/agents/`
2. **Mount skills** — From AgentConfig.skills, mount each to container's `~/.claude/skills/`
3. **Apply system prompt** — Pass AgentConfig.system_prompt via `--append-system-prompt`
4. **Start agent with task** — DAG Node.prompt becomes the initial message

### Prompt Layering

```
Claude's default system prompt
  + AgentConfig.system_prompt (agent's role/persona)
  + DAG Node.prompt (task instruction as first user message)
```

## Clean Separation

| Layer | Location | Answers |
|-------|----------|---------|
| GlobalSkills | `~/.i-love-you-3000/skills/` | What Claude Code skills exist? |
| AgentConfig | `~/.i-love-you-3000/agents/` | What can this agent do? (persona + skills) |
| DAG Node | `<project>/.i-love-you-3000/dag.json` | What task runs? Which agent? What instruction? |

## Migration

### Changes Required

1. **DAG.Node struct** — Remove `:skill`, add `:agent_config`, `:prompt`
2. **DAG JSON parsing** — Handle new fields, ignore old `skill` field
3. **DAG Editor UI** — Replace skill input with agent_config dropdown + prompt textarea
4. **SandboxSupervisor** — Read agent_config + prompt from DAG node when spawning

### No Changes Needed

- AgentConfig module (already correct)
- GlobalSkills module (already correct)
- Settings.AgentsLive (already correct)

### Backwards Compatibility

- Old `skill` field in dag.json is ignored
- Missing `agent_config` and `prompt` default to nil
