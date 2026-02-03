# Docker Sandbox: Usage and Known Issues

Reference documentation for Docker sandbox CLI behavior, bugs we've encountered, and workarounds implemented in I Love You 3000.

## What is Docker Sandbox?

Docker Sandbox is Docker's official isolation mechanism for AI coding agents like Claude Code. It provides containerized environments where agents can work without compromising the host system.

Official documentation: [Docker Sandboxes | Docker Docs](https://docs.docker.com/ai/sandboxes)

## Basic Usage

### Command Structure

```bash
docker sandbox run [sandbox-options] <command> [command-options]
```

For Claude Code specifically:

```bash
docker sandbox run \
  --template orchestrator-agent \
  --credentials host \
  -w /path/to/workspace \
  claude \
    --input-format stream-json \
    --output-format stream-json \
    --verbose \
    -p "your prompt"
```

**Critical:** Flag order matters. Sandbox options must come before `claude`, and Claude options must come after. Mixing them causes "unknown flag" errors.

### Key Flags

**Sandbox options** (before command):
- `--template <name>` - Which Docker image to use
- `--credentials host` - Use credentials from host machine
- `--name <name>` - Name for the sandbox instance
- `-w <path>` - Workspace directory (mounted automatically)
- `-v <host>:<container>` - Additional volume mounts
- `-e KEY=VALUE` - Environment variables

**Claude options** (after `claude`):
- `--input-format stream-json` - Accept NDJSON input on stdin
- `--output-format stream-json` - Emit NDJSON output on stdout
- `--verbose` - Include detailed message information (required with stream-json)
- `--resume <session-id>` - Resume previous conversation
- `-p "prompt"` - Initial prompt

### Stream-JSON Format

Newline-delimited JSON (NDJSON) - one complete JSON object per line:

```json
{"type": "system", "subtype": "init", "session_id": "abc123"}
{"type": "assistant", "message": {"role": "assistant", "content": [...]}}
{"type": "result", "subtype": "success"}
```

Parse line-by-line, each line is independent.

## Base Images

Claude Code provides base template images at `docker/sandbox-templates:claude-code`.

We extend this for our orchestrator agents:

```dockerfile
FROM docker/sandbox-templates:claude-code

# Add project-specific tools
RUN go install github.com/steveyegge/beads/cmd/bd@latest
ENV PATH="${PATH}:/home/agent/go/bin"
```

Built image is named `orchestrator-agent` and used as default template.

Project-specific images can extend `orchestrator-agent` to add additional tools.

## Known Bugs and Workarounds

### Bug 1: Credentials Lost After Container Removal

**Issue:** [docker/for-mac#7827](https://github.com/docker/for-mac/issues/7827)

**Status:** Open (filed Jan 2026, needs triage)

**Symptom:** After running `docker sandbox rm`, Claude credentials are lost. Next `docker sandbox run --credentials host` fails authentication.

**Root cause:** Docker sandbox stores credentials in container filesystem (`/home/agent/.claude/`) instead of the persistent volume `docker-claude-sandbox-data`. When the container is removed, credentials vanish.

**Expected behavior:** Credentials should persist in the named volume across container removals.

**Our workaround:** Mount a named Docker volume at `/home/agent/.claude`:

```bash
docker sandbox run \
  -v orchestrator-claude-credentials:/home/agent/.claude \
  claude ...
```

On orchestrator startup, we seed this volume with credentials from the host:

```elixir
# Read host credentials
{:ok, content} = File.read("~/.claude/.credentials.json")
encoded = Base.encode64(content)

# Write to volume using throwaway alpine container
System.cmd("docker", [
  "run", "--rm",
  "-v", "orchestrator-claude-credentials:/target",
  "alpine", "sh", "-c",
  "echo '#{encoded}' | base64 -d > /target/.credentials.json && chown -R 1000:1000 /target"
])
```

See implementation: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:724`

**Related deprecated workaround:** `docker/orchestrator/credential-sync.sh` was an earlier attempt using container-level syncing. No longer used, but kept for reference.

---

### Bug 2: Interactive Credential Prompt Hangs PTY

**Issue:** No public bug report (behavior discovered in our testing)

**Symptom:** `docker sandbox run` hangs indefinitely with no output when a sandbox already exists for the workspace with different credentials.

**Root cause:** Docker sandbox CLI prompts interactively:

```
A sandbox for this workspace already exists with different credentials.
Do you want to (r)euse, (o)verwrite, or (c)ancel?
```

When using ExPTY (pseudo-terminal library), there's no stdin available to answer the prompt, so it hangs forever.

**Our workaround:** Remove stale sandboxes before spawning:

```elixir
defp remove_existing_sandbox(codebase_path) do
  case System.cmd("docker", ["sandbox", "ls", "-q"]) do
    {output, 0} ->
      output
      |> String.split("\n", trim: true)
      |> Enum.each(fn sandbox_id ->
        # Inspect each sandbox
        case System.cmd("docker", ["sandbox", "inspect", sandbox_id]) do
          {json, 0} ->
            # Only remove if: status=exited AND workspace matches
            if stale_sandbox_for_workspace?(json, codebase_path) do
              System.cmd("docker", ["sandbox", "rm", sandbox_id])
            end
        end
      end)
  end
end
```

**Why only remove exited sandboxes?** Running sandboxes might belong to other agents working on the same workspace in parallel. We only clean up dead ones.

See implementation: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex:238`

---

### Bug 3: --verbose Required for Complete stream-json

**Issue:** No public bug report (discovered through testing)

**Symptom:** When using `--output-format stream-json` without `--verbose`, some message types are missing or incomplete.

**Root cause:** Claude Code only emits full message detail in verbose mode.

**Our workaround:** Always pair `--output-format stream-json` with `--verbose`:

```bash
docker sandbox run claude \
  --output-format stream-json \
  --verbose \  # Required
  -p "prompt"
```

See implementation: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex:207`

---

### Bug 4: ANSI Escape Codes in stream-json Output

**Issue:** No public bug report (discovered through testing)

**Symptom:** JSON parsing fails with "unexpected character" errors when parsing stream-json output.

**Root cause:** Claude Code emits ANSI escape sequences (colors, cursor positioning, window titles) even in stream-json mode. These codes end up inside what should be pure JSON.

**Example raw output:**
```
\e[0m{"type": "assistant", ...}\e]0;Claude Code\a
```

**Our workaround:** Strip ANSI codes before JSON parsing:

```elixir
def parse_ndjson_output(raw) do
  cleaned =
    raw
    # Strip CSI sequences: \e[...m (colors, cursor movement)
    |> then(&Regex.replace(~r/\e\[[0-9;]*[a-zA-Z]/, &1, ""))
    # Strip OSC sequences: \e]...(\a|\e\\) (window titles, etc.)
    |> then(&Regex.replace(~r/\e\][^\a\e]*(?:\a|\e\\)/, &1, ""))
    |> String.trim()

  Jason.decode(cleaned)
end
```

See implementation: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:431`

---

### Quirk: Sandbox Name Reuse

**Behavior:** `docker sandbox run --name <name>` reuses existing sandbox if the name already exists, even if template or credentials differ.

**Problem:** If you spawn with `--name my-sandbox --template image-a`, then later spawn with `--name my-sandbox --template image-b`, Docker reuses the old container (with `image-a`).

**Our workaround:** Generate unique names with timestamps:

```elixir
timestamp = System.system_time(:millisecond)
sandbox_name = "orchestrator-#{timestamp}"
```

Every spawn gets a fresh container.

See implementation: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex:169`

## Docker Sandbox Management

### List sandboxes
```bash
docker sandbox ls
```

Shows: ID, workspace path, status (running/exited), template, credentials source.

### Inspect sandbox
```bash
docker sandbox inspect <sandbox-id>
```

Returns JSON with full configuration.

### Remove sandbox
```bash
docker sandbox rm <sandbox-id>
```

Deletes container and its filesystem (but NOT mounted volumes).

### Prune stale sandboxes
```bash
docker sandbox prune
```

Removes all exited sandboxes.

## Credential Setup

Users must authenticate once on the host:

```bash
claude /login
```

This creates `~/.claude/.credentials.json` with Anthropic API key.

Our orchestrator seeds this into the `orchestrator-claude-credentials` volume on startup (see Bug 1 workaround above).

**Troubleshooting:** If agents fail authentication:
1. Check host credentials exist: `ls ~/.claude/.credentials.json`
2. Re-login: `claude /login`
3. Restart orchestrator (re-seeds volume)

## Session Management

Claude Code assigns a `session_id` to each conversation, enabling resume after container restart:

```json
{"type": "system", "subtype": "init", "session_id": "abc123"}
```

To resume:

```bash
docker sandbox run claude --resume abc123 -p "continue conversation"
```

Claude loads previous conversation history and continues from there.

**Our usage:** Lead agents (user chat) support resume. Workers (one-shot tasks) do not.

## Security Considerations

**Important:** The `--mount-docker-socket` flag gives agents root-level access to your Docker daemon. Never use this flag unless you fully trust the agent's code.

See: [Docker Sandboxes: Run Claude Code and More Safely](https://www.docker.com/blog/docker-sandboxes-run-claude-code-and-other-coding-agents-unsupervised-but-safely/)

**Our approach:** Agents never get Docker socket access. When we need to build Docker images, the agent writes files (Dockerfile, manifest) and exits. The orchestrator (running on host) performs the actual `docker build`.

See design: `docs/plans/2026-01-25-secure-image-builder-design.md`

## Volume Mounts

Sandbox `-w` flag automatically mounts the workspace:

```bash
docker sandbox run -w /path/to/project claude ...
```

The workspace appears at the same path inside the container.

**Additional volumes:** Use `-v` flag:

```bash
docker sandbox run \
  -v /host/path:/container/path \
  claude ...
```

**Limitation on Docker Desktop:** File Sharing settings restrict which host paths can be mounted. Only paths in configured directories work.

See: [Configure Claude Code | Docker Docs](https://docs.docker.com/ai/sandboxes/claude-code/)

## Environment Variables

Pass to sandbox with `-e`:

```bash
docker sandbox run \
  -e DEBUG=1 \
  -e PROJECT_NAME=my-project \
  claude ...
```

Variables are available inside the container.

## Sources

- [Docker Sandboxes | Docker Docs](https://docs.docker.com/ai/sandboxes)
- [Configure Claude Code | Docker Docs](https://docs.docker.com/ai/sandboxes/claude-code/)
- [Sandboxing - Claude Code Docs](https://code.claude.com/docs/en/sandboxing)
- [Docker Sandboxes: Run Claude Code and More Safely](https://www.docker.com/blog/docker-sandboxes-run-claude-code-and-other-coding-agents-unsupervised-but-safely/)
- [[SOLUTION] Claude Docker Sandbox - Credentials Lost After `docker sandbox rm` · Issue #7827 · docker/for-mac](https://github.com/docker/for-mac/issues/7827)
