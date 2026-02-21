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

## Docker Desktop Version History & Compatibility

Our orchestrator was originally built against Docker Desktop v4.55. Docker has made significant changes to sandbox architecture since then. This section tracks those changes and their impact on our code.

### v4.55 (Our Baseline)

Container-based sandboxes on all platforms. The `docker sandbox run` command creates a Docker container with:
- Workspace mounted at the same host path
- Credential forwarding via `--credentials host`
- Template images via `--template`
- Volume mounts via `-v`
- Environment variables via `-e`

This is what our `port_runner.ex` `build_command/1` targets.

### v4.56–v4.57 (Incremental)

Minor fixes and stability improvements. No breaking changes to sandbox CLI. Our code works without modification.

### v4.58 (Major Architecture Change — macOS/Windows Only)

Docker moved sandboxes from containers to **microVMs** on macOS and Windows. Key changes:

**New command syntax (macOS/Windows):**
```bash
# Old (v4.55, container-based):
docker sandbox run --template my-image --credentials host -w /path claude --output-format stream-json -p "prompt"

# New (v4.58+, microVM-based on macOS/Windows):
docker sandbox run --image my-image --credentials host claude -w /path -- --output-format stream-json -p "prompt"
```

Changes:
- `--template` renamed to `--image`
- `-w` moved from sandbox options to after the command name
- `--` separator required between sandbox/command options and Claude options
- Positional command argument (`claude`) now comes earlier in the arg list

**Linux is unaffected.** Linux still uses the legacy container-based sandbox implementation. Docker's rationale: Linux already has native container isolation (no VM layer needed), so the microVM migration only applies to macOS and Windows where Docker Desktop runs containers inside a Linux VM anyway.

**Impact on our code:** Our orchestrator runs on Linux, so **no changes needed right now**. If we ever need macOS/Windows support, `build_command/1` in `port_runner.ex` would need a platform-aware code path.

### v4.59–v4.60 (Bug Fixes)

- v4.59: Improved credential proxy reliability
- v4.60: Fixed OAuth token forwarding in sandboxes (previously broken for Anthropic Max plan users)
- v4.60.1: Fixed a race condition where multiple sandboxes sharing the same credential volume could corrupt tokens during concurrent refresh

### Current State (v4.61+)

Container-based sandboxes on Linux remain stable. The `docker sandbox` subcommand on Linux still uses the same syntax as v4.55. Our `port_runner.ex` command builder continues to work.

**Watch for:** Docker has indicated that Linux may eventually migrate to microVMs for parity. If/when that happens, we'll need to update `build_command/1`.

### Version Compatibility Matrix

| Feature | Linux (container) | macOS/Win (microVM, v4.58+) |
|---|---|---|
| `--template` flag | Works | Renamed to `--image` |
| `-w` placement | Before command | After command |
| `--` separator | Not needed | Required |
| `--credentials host` | Works | Works |
| `-v` volume mounts | Works | Works (some path restrictions) |
| `-e` env vars | Works | Works |
| `sandbox ls/inspect/rm` | Works | Works (different output format) |
| Network isolation | Bridge network | microVM network (more isolated) |

---

## Anthropic Max Plan Credentials

We use an **Anthropic Max subscription** ($100/mo or $200/mo) rather than API keys. Max plan usage is included in the subscription, making it significantly cheaper for sustained agent workloads than per-token API billing.

### How Max Credentials Work

Max plan authentication uses **OAuth**, not API keys:

1. User runs `claude /login` on the host
2. Browser-based OAuth flow authenticates with Anthropic
3. Tokens stored at `~/.claude/.credentials.json` (Linux) or `~/Library/Application Support/Claude/credentials.json` (macOS)

The credentials file contains:

```json
{
  "oauthAccount": {
    "accessToken": "sk-ant-oat01-...",
    "refreshToken": "sk-ant-ort01-...",
    "expiresAt": "2026-02-08T04:00:00.000Z",
    "scopes": ["user:inference", "user:profile"],
    "accountUuid": "...",
    "planType": "max_5x"
  }
}
```

- **Access token** (`sk-ant-oat01-`): Short-lived (~8 hours), used for API calls
- **Refresh token** (`sk-ant-ort01-`): Long-lived, used to get new access tokens
- Token refresh happens automatically when the access token expires

### Credential Forwarding to Sandboxes

The `--credentials host` flag tells Docker to forward host credentials into the sandbox. On Linux (container-based), this works via a **credential proxy**:

1. Docker injects `apiKeyHelper: "echo proxy-managed"` into the container's Claude settings
2. Claude Code inside the container uses this helper instead of reading `.credentials.json` directly
3. The proxy tunnels auth requests back to the host's credential store

This means the container never holds raw tokens — the host manages token refresh centrally.

### Our Credential Volume Workaround

We mount a persistent credential volume (see Bug 1 above) as a fallback for when the credential proxy fails. The volume is seeded from host credentials on orchestrator startup.

**Important nuance with Max plan:** When seeding from `~/.claude/.credentials.json`, the access token may be expired by the time an agent uses it. Claude Code handles this transparently — it uses the refresh token to get a new access token. However, if multiple containers share the same volume and try to refresh simultaneously, there's a small race window where one container's refresh invalidates the other's token.

**Mitigation:** The credential proxy (`--credentials host`) avoids this entirely by centralizing token management on the host. Our volume mount is a belt-and-suspenders fallback, not the primary auth path.

### Known Credential Issues

**OAuth users locked out in v4.58.x (Fixed in v4.60.1):**
Docker v4.58's microVM migration broke the credential proxy for OAuth-based auth (including Max plan). Sandboxes would fail with authentication errors even with `--credentials host`. This was fixed in v4.60.1. Since we run on Linux (container-based, not microVM), we were never affected, but it's worth knowing for macOS/Windows compatibility.

**Token refresh race condition with shared volumes:**
If multiple containers mount the same credential volume and their access tokens expire simultaneously, concurrent refresh attempts can corrupt the credentials file. Each refresh generates a new refresh token, invalidating the previous one — so the last writer wins and other containers get 401 errors.

Our mitigation: We use `--credentials host` as the primary auth mechanism (host-managed, no races). The volume mount is a fallback. If we ever see auth failures in parallel agent runs, this race condition is the likely cause.

**Stale credentials after Max plan changes:**
If the user changes their Max plan tier (e.g., from 5x to 20x), the existing credentials remain valid but the plan tier in the token metadata may be stale. Running `claude /login` again refreshes everything. The orchestrator re-seeds the credential volume on startup, so a restart after re-login picks up the new plan.

### Max Plan Rate Limits

Max plan rate limits are per-account, not per-container. Running N parallel agents all using the same Max subscription means they share the same rate limit pool:

- **Max 5x ($100/mo):** 5x the standard rate limits
- **Max 20x ($200/mo):** 20x the standard rate limits

For parallel agent orchestration, the 20x plan is strongly recommended. With the 5x plan, 3-4 parallel agents can easily hit rate limits during burst activity.

### Credential Troubleshooting

1. **Agents fail auth immediately:** Check `~/.claude/.credentials.json` exists and has valid `oauthAccount`. Re-run `claude /login` if needed.
2. **Agents fail auth after hours:** Access token expired and refresh failed. Check that `--credentials host` is being passed (it is, in our `build_command/1`). If using volume fallback, restart orchestrator to re-seed.
3. **Intermittent auth failures in parallel runs:** Likely the token refresh race condition. Ensure `--credentials host` is the primary auth path. Consider whether the credential volume mount is still needed.
4. **Auth works for first agent but not subsequent:** The credential proxy may be rate-limited or the refresh token was rotated by the first agent. `--credentials host` with the proxy should handle this transparently.

---

## Network Isolation & Blackboard Connectivity

### Container-Based (Linux, Current)

Sandboxes use Docker's bridge network by default. Containers can reach the host via `host.docker.internal` (Docker Desktop) or the bridge gateway IP. Our blackboard MCP server listens on `127.0.0.1:4003` on the host, and agents connect to it via the host-accessible address.

**Current approach:** We inject the MCP config into agents with the blackboard server URL pointing to the host. On Docker Desktop for Linux, `host.docker.internal` resolves to the host.

### microVM-Based (macOS/Windows, v4.58+)

microVMs have stricter network isolation than containers. Host access works differently:
- `host.docker.internal` still resolves, but traffic goes through a virtual network interface
- Port access may require explicit exposure depending on Docker Desktop settings
- Some users report needing `--network host` equivalent for microVM sandboxes

**Impact on blackboard:** If we ever run on macOS/Windows with v4.58+ microVMs, we may need to adjust how agents reach the blackboard MCP server. For now (Linux, containers), the current approach works.

---

## Sources

- [Docker Sandboxes | Docker Docs](https://docs.docker.com/ai/sandboxes)
- [Configure Claude Code | Docker Docs](https://docs.docker.com/ai/sandboxes/claude-code/)
- [Sandboxing - Claude Code Docs](https://code.claude.com/docs/en/sandboxing)
- [Docker Sandboxes: Run Claude Code and More Safely](https://www.docker.com/blog/docker-sandboxes-run-claude-code-and-other-coding-agents-unsupervised-but-safely/)
- [[SOLUTION] Claude Docker Sandbox - Credentials Lost After `docker sandbox rm` · Issue #7827 · docker/for-mac](https://github.com/docker/for-mac/issues/7827)
- [Docker Desktop Release Notes](https://docs.docker.com/desktop/release-notes/)
- [Claude Code Authentication Docs](https://docs.claude.com/en/docs/authentication)
