# Sandbox Probe Design

## Overview

Interactive observability tooling for debugging and verifying sandbox behavior during development. Allows Claude (via project_eval) to spawn sandboxes, interact with them, and verify they have the correct configuration and behavior.

## Problem

Current integration tests verify containers spawn and run, but don't verify deep behavior like:
- Does the agent have the brainstorming skill loaded?
- Can it actually use the tools it's supposed to have?
- What's the container environment look like?

We need tooling that lets Claude interactively probe a running sandbox.

## Solution

### API

**Module:** `Orchestrator.Testing.SandboxProbe`

```elixir
# Spawn a sandbox with specific configuration
{:ok, probe} = SandboxProbe.spawn(
  project_path: "/path/to/project",
  agent_config: "lead",  # or %AgentConfig{} struct
  skills: ["brainstorming", "tdd"]
)

# Send a message and get response
{:ok, response} = SandboxProbe.chat(probe, "Hello, what skills do you have?")

# Introspect what was configured
config = SandboxProbe.get_config(probe)
# => %{skills: [...], claude_md: "...", agents_md: "...", ...}

# Inspect container environment
{:ok, output} = SandboxProbe.exec(probe, "ls -la ~/.claude/")
{:ok, env} = SandboxProbe.exec(probe, "env | grep CLAUDE")

# Cleanup
:ok = SandboxProbe.stop(probe)
```

### Probe Struct

```elixir
defmodule SandboxProbe do
  defstruct [:container_id, :supervisor, :config, :pubsub]
end
```

### Integration

**Spawning:** Uses `SandboxSupervisor.spawn_lead/2` - same code path as UI.

**Chat channel:** Uses Phoenix PubSub. Probe subscribes to `"agent:#{container_id}"`.

**Container exec:** Uses `System.cmd("docker", ["exec", ...])`.

**Config introspection:** Stored in probe struct at spawn time.

### Chat Data Flow

```
┌─────────────────┐     publish      ┌─────────────────┐
│  SandboxProbe   │ ───────────────► │  Phoenix PubSub │
│  (your test)    │                  │                 │
└─────────────────┘                  └────────┬────────┘
        ▲                                     │
        │                                     ▼
        │ receive                    ┌─────────────────┐
        │                            │  AgentChannel   │
        │                            │  (in container) │
        └────────────────────────────┴─────────────────┘
```

**Send:**
```elixir
Phoenix.PubSub.broadcast(pubsub, "agent:#{id}:input", %{
  type: "user_message",
  content: message
})
```

**Receive:**
```elixir
Phoenix.PubSub.subscribe(pubsub, "agent:#{id}:output")

receive do
  %{type: "assistant_message", content: content} -> {:ok, content}
after
  timeout -> {:error, :timeout}
end
```

### Container Inspection

```elixir
def exec(%SandboxProbe{container_id: id}, command) do
  case System.cmd("docker", ["exec", id, "sh", "-c", command], stderr_to_stdout: true) do
    {output, 0} -> {:ok, String.trim(output)}
    {output, code} -> {:error, {code, output}}
  end
end
```

**Common patterns:**
```elixir
# Check installed tools
{:ok, _} = SandboxProbe.exec(probe, "which emacs")

# Read a file
{:ok, content} = SandboxProbe.exec(probe, "cat ~/.claude/settings.json")

# List skills directory
{:ok, skills} = SandboxProbe.exec(probe, "ls /project/.claude/skills/")
```

### Usage via project_eval

Claude uses this through Tidewave's project_eval:

```elixir
# Spawn a sandbox with brainstorming skill
{:ok, probe} = Orchestrator.Testing.SandboxProbe.spawn(
  project_path: "/home/stag/src/projects/org-gtd.el",
  skills: ["brainstorming"]
)

# Ask it what skills it has
{:ok, response} = Orchestrator.Testing.SandboxProbe.chat(
  probe,
  "What skills are available to you? List them."
)

# Verify the response mentions brainstorming
String.contains?(response, "brainstorming")
# => true

# Check the container has the skill files
{:ok, files} = Orchestrator.Testing.SandboxProbe.exec(
  probe,
  "ls /project/.claude/skills/"
)

# Cleanup
Orchestrator.Testing.SandboxProbe.stop(probe)
```

## Success Criteria

1. Can spawn a sandbox with specific skills/config via project_eval
2. Can send messages and receive responses
3. Can query what config was passed at spawn time
4. Can run commands inside the container to inspect environment
5. Claude can verify agent behavior by analyzing responses
