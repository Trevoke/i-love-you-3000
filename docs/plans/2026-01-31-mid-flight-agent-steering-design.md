# Mid-Flight Agent Steering

## Goal

Allow users to send messages to running pipeline agents mid-turn, injecting guidance into the agent's stdin without stopping or restarting it.

## Architecture

Data flow:

```
User types in UI -> PipelineDetailLive -> SandboxSupervisor.steer_agent -> PortRunner.send_input -> PTY stdin -> Claude Code
```

Three changes across three files. `PortRunner.send_input` already exists and formats stream-json correctly — it just isn't wired up.

## Changes

### AgentDetailPanel (`agent_detail_panel.ex`)

- Expand `can_correct?` to return true for `:running` agents (currently only `:failed`, `:stopped`, `nil`)
- Change input placeholder: "Send message..." for running agents, "Send correction..." for failed/stopped
- Reuse existing `{:send_correction, node_id, container_id, message}` event to parent

### PipelineDetailLive (`pipeline_detail_live.ex`)

- In `handle_info({:send_correction, ...})`, fetch container status first
- If `:running` -> call `SandboxSupervisor.steer_agent`
- If `:terminated` or `:stopped` -> call `SandboxSupervisor.resume_agent` (existing behavior)

### SandboxSupervisor (`sandbox_supervisor.ex`)

- Add client API: `steer_agent(server, container_id, message)`
- Add `handle_call({:steer_agent, container_id, message})`:
  - Look up container and sandbox ref
  - Call `state.runner.send_input(ref, message, container.session_id)`
  - Return `:ok` or `{:error, reason}`
- No container state changes — agent keeps running

### PortRunner (`port_runner.ex`)

No changes. `send_input/3` and `format_input_message/2` already work.

## Verification Result

**Confirmed: outcome 2.** Claude Code queues stdin messages and processes them between agentic turns.

Test: spawned a local Claude with `--input-format stream-json` and a multi-tool task. After 8 seconds (agent mid-way through tool use, no `result` message yet), injected a steering message via PTY stdin. The agent processed the message and included the steered content in its output.

The message is read between tool-use cycles, not mid-LLM-generation. From the user's perspective this is effectively real-time — the agent sees the steering on its next stdin read and incorporates it into its ongoing work. `PortRunner.send_input` writes directly to the PTY, which is the same mechanism.

## Scope

- All pipeline agents are steerable (no filtering or flags)
- No pipeline-level effect — steering is purely conversation-level
- ~30 lines of new code across 3 files

## Non-Goals

- No "steerable" flag on DAG nodes
- No pausing downstream units on steer
- No metadata tracking of steering events
