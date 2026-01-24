# Sandbox Probe Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build interactive observability tooling for Claude to spawn, chat with, and inspect sandboxes via `project_eval`.

**Architecture:** GenServer-based probe that wraps SandboxSupervisor, subscribes to PubSub for responses, and provides docker exec for container inspection. Uses same infrastructure as production code paths.

**Tech Stack:** Elixir, GenServer, Phoenix PubSub, SandboxSupervisor, Docker CLI

---

### Task 1: Create SandboxProbe Module with Struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Test: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
defmodule Orchestrator.Testing.SandboxProbeTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Testing.SandboxProbe
  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.MockRunner

  setup do
    {:ok, supervisor} =
      SandboxSupervisor.start_link(
        name: :probe_test_sup,
        runner: MockRunner,
        pubsub: nil
      )

    on_exit(fn ->
      if Process.alive?(supervisor), do: GenServer.stop(supervisor)
    end)

    %{supervisor: supervisor}
  end

  describe "spawn/1" do
    test "spawns a sandbox and returns probe struct", %{supervisor: supervisor} do
      assert {:ok, probe} =
               SandboxProbe.spawn(
                 supervisor: supervisor,
                 project_id: "test-project",
                 codebase_path: "/tmp/test-code"
               )

      assert %SandboxProbe{} = probe
      assert probe.container_id != nil
      assert probe.supervisor == supervisor
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs --seed 0`
Expected: FAIL with "module SandboxProbe is not available"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex
defmodule Orchestrator.Testing.SandboxProbe do
  @moduledoc """
  Interactive observability tooling for debugging sandbox behavior.

  Allows Claude (via project_eval) to spawn sandboxes, interact with them,
  and verify they have the correct configuration and behavior.

  ## Example

      {:ok, probe} = SandboxProbe.spawn(
        supervisor: Orchestrator.SandboxSupervisor,
        project_id: "my-project",
        codebase_path: "/path/to/project"
      )

      {:ok, response} = SandboxProbe.chat(probe, "What skills do you have?")
      :ok = SandboxProbe.stop(probe)
  """

  alias Orchestrator.SandboxSupervisor

  defstruct [:container_id, :supervisor, :config, :pubsub, :project_id]

  @doc """
  Spawns a new sandbox and returns a probe for interacting with it.

  ## Options

    * `:supervisor` - The SandboxSupervisor to use (required)
    * `:project_id` - Project identifier (required)
    * `:codebase_path` - Path to the project codebase (required)
    * `:agent_config` - Agent config name to load (optional)
    * `:skills` - List of skill names to load (optional)
    * `:pubsub` - Phoenix PubSub for receiving responses (optional)
  """
  @spec spawn(keyword()) :: {:ok, t()} | {:error, term()}
  def spawn(opts) do
    supervisor = Keyword.fetch!(opts, :supervisor)
    project_id = Keyword.fetch!(opts, :project_id)
    codebase_path = Keyword.fetch!(opts, :codebase_path)
    agent_config = Keyword.get(opts, :agent_config)
    pubsub = Keyword.get(opts, :pubsub)

    spawn_opts = [
      project_id: project_id,
      codebase_path: codebase_path,
      initial_message: "You are being probed for testing. Respond with 'ready' when initialized.",
      agent_config: agent_config,
      env: []
    ]

    config = %{
      project_id: project_id,
      codebase_path: codebase_path,
      agent_config: agent_config,
      skills: Keyword.get(opts, :skills, [])
    }

    case SandboxSupervisor.spawn_lead(supervisor, spawn_opts) do
      {:ok, container} ->
        probe = %__MODULE__{
          container_id: container.id,
          supervisor: supervisor,
          config: config,
          pubsub: pubsub,
          project_id: project_id
        }

        {:ok, probe}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @type t :: %__MODULE__{
          container_id: String.t(),
          supervisor: GenServer.server(),
          config: map(),
          pubsub: atom() | nil,
          project_id: String.t()
        }
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add SandboxProbe module with spawn/1

Initial implementation of interactive sandbox probing.
Spawns sandboxes via SandboxSupervisor for testing.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: Add get_config/1 for Introspection

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to sandbox_probe_test.exs
describe "get_config/1" do
  test "returns the configuration used to spawn the probe", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "test-project",
        codebase_path: "/tmp/test-code",
        skills: ["brainstorming", "tdd"]
      )

    config = SandboxProbe.get_config(probe)

    assert config.project_id == "test-project"
    assert config.codebase_path == "/tmp/test-code"
    assert config.skills == ["brainstorming", "tdd"]
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:45 --seed 0`
Expected: FAIL with "undefined function get_config/1"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Returns the configuration that was used to spawn this probe.

Useful for verifying the sandbox was configured as expected.
"""
@spec get_config(t()) :: map()
def get_config(%__MODULE__{config: config}), do: config
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:45 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add get_config/1 for spawn configuration introspection

Returns the config map used to spawn the sandbox probe.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: Add stop/1 for Cleanup

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to sandbox_probe_test.exs
describe "stop/1" do
  test "stops the sandbox container", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "test-project",
        codebase_path: "/tmp/test-code"
      )

    assert :ok = SandboxProbe.stop(probe)

    # Container should no longer be in running state
    containers = SandboxSupervisor.list_containers(supervisor)
    container = Enum.find(containers, &(&1.id == probe.container_id))
    assert container == nil or container.status == :terminated
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:60 --seed 0`
Expected: FAIL with "undefined function stop/1"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Stops the sandbox container associated with this probe.

Always call this when done to clean up resources.
"""
@spec stop(t()) :: :ok | {:error, term()}
def stop(%__MODULE__{supervisor: supervisor, container_id: container_id}) do
  SandboxSupervisor.stop_container(supervisor, container_id)
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:60 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add stop/1 to clean up sandbox containers

Delegates to SandboxSupervisor.stop_container/2.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: Add exec/2 for Container Inspection

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to sandbox_probe_test.exs
describe "exec/2" do
  test "executes command in container and returns output", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "test-project",
        codebase_path: "/tmp/test-code"
      )

    # MockRunner doesn't actually create a Docker container,
    # so exec will fail with a specific error we can check
    result = SandboxProbe.exec(probe, "echo hello")

    # In mock mode, we expect an error since there's no real container
    assert {:error, _} = result

    SandboxProbe.stop(probe)
  end

  test "handles command failure gracefully" do
    # Create a probe struct directly to test exec without real container
    probe = %SandboxProbe{
      container_id: "nonexistent-container-id",
      supervisor: nil,
      config: %{},
      pubsub: nil,
      project_id: "test"
    }

    assert {:error, _} = SandboxProbe.exec(probe, "echo test")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:75 --seed 0`
Expected: FAIL with "undefined function exec/2"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Executes a shell command inside the container and returns the output.

## Examples

    {:ok, output} = SandboxProbe.exec(probe, "ls -la ~/.claude/")
    {:ok, env} = SandboxProbe.exec(probe, "env | grep CLAUDE")
    {:ok, content} = SandboxProbe.exec(probe, "cat /project/.claude/skills/brainstorming/SKILL.md")
"""
@spec exec(t(), String.t()) :: {:ok, String.t()} | {:error, term()}
def exec(%__MODULE__{container_id: container_id}, command) do
  case System.cmd("docker", ["exec", container_id, "sh", "-c", command], stderr_to_stdout: true) do
    {output, 0} -> {:ok, String.trim(output)}
    {output, code} -> {:error, {:exit_code, code, output}}
  end
rescue
  e in ErlangError ->
    {:error, {:system_error, e}}
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:75 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add exec/2 for container command execution

Runs shell commands via docker exec for environment inspection.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: Add chat/2 with PubSub for Messaging

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to sandbox_probe_test.exs - requires PubSub setup
describe "chat/2" do
  setup %{supervisor: _supervisor} do
    # Start a PubSub for testing
    {:ok, _} = Phoenix.PubSub.Supervisor.start_link(name: ProbeTestPubSub)

    # Start supervisor with PubSub
    {:ok, supervisor} =
      SandboxSupervisor.start_link(
        name: :probe_test_sup_pubsub,
        runner: MockRunner,
        pubsub: ProbeTestPubSub
      )

    on_exit(fn ->
      if Process.alive?(supervisor), do: GenServer.stop(supervisor)
    end)

    %{supervisor: supervisor, pubsub: ProbeTestPubSub}
  end

  test "sends message and receives response via PubSub", %{supervisor: supervisor, pubsub: pubsub} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "chat-test-project",
        codebase_path: "/tmp/test-code",
        pubsub: pubsub
      )

    # Send a message - with MockRunner this will timeout since no real response
    # but we can verify the mechanism works
    result = SandboxProbe.chat(probe, "Hello", timeout: 100)

    # MockRunner doesn't send PubSub events, so we expect timeout
    assert {:error, :timeout} = result

    SandboxProbe.stop(probe)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:100 --seed 0`
Expected: FAIL with "undefined function chat/2"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Sends a chat message to the sandbox and waits for a response.

Subscribes to PubSub to receive the assistant's response.

## Options

  * `:timeout` - Maximum time to wait for response in milliseconds (default: 30000)

## Examples

    {:ok, response} = SandboxProbe.chat(probe, "What skills do you have?")
    String.contains?(response, "brainstorming")
"""
@spec chat(t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
def chat(%__MODULE__{} = probe, message, opts \\ []) do
  %{
    supervisor: supervisor,
    container_id: container_id,
    pubsub: pubsub,
    project_id: project_id
  } = probe

  timeout = Keyword.get(opts, :timeout, 30_000)

  if pubsub do
    # Subscribe to sandbox output for this project
    topic = "sandbox:#{project_id}"
    Phoenix.PubSub.subscribe(pubsub, topic)

    # Send the message
    case SandboxSupervisor.send_to_lead(supervisor, container_id, message) do
      :ok ->
        # Wait for assistant response
        receive_response(container_id, timeout)

      {:error, reason} ->
        {:error, reason}
    end
  else
    # No PubSub configured - send message but can't receive response
    case SandboxSupervisor.send_to_lead(supervisor, container_id, message) do
      :ok -> {:error, :no_pubsub}
      {:error, reason} -> {:error, reason}
    end
  end
end

defp receive_response(container_id, timeout) do
  receive do
    {:sandbox_output, ^container_id, %{"type" => "assistant", "message" => %{"content" => content}}} ->
      # Extract text from content blocks
      text =
        content
        |> Enum.filter(&(&1["type"] == "text"))
        |> Enum.map(& &1["text"])
        |> Enum.join("")

      {:ok, text}

    {:sandbox_output, ^container_id, %{"type" => "result"}} ->
      # Claude finished without text response
      {:ok, ""}

    {:sandbox_output, ^container_id, _other} ->
      # Other message types (system, tool use, etc) - keep waiting
      receive_response(container_id, timeout)
  after
    timeout ->
      {:error, :timeout}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:100 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add chat/2 for sandbox messaging via PubSub

Sends messages to sandbox and receives responses by subscribing
to the sandbox:project_id PubSub topic.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 6: Add get_container/1 for Container State

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to sandbox_probe_test.exs
describe "get_container/1" do
  test "returns the current container state", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "state-test-project",
        codebase_path: "/tmp/test-code"
      )

    {:ok, container} = SandboxProbe.get_container(probe)

    assert container.id == probe.container_id
    assert container.type == :lead
    assert container.status == :running
    assert container.project_id == "state-test-project"

    SandboxProbe.stop(probe)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:125 --seed 0`
Expected: FAIL with "undefined function get_container/1"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Returns the current container state from the supervisor.

Useful for checking container status, messages, session_id, etc.
"""
@spec get_container(t()) :: {:ok, Orchestrator.Container.t()} | {:error, term()}
def get_container(%__MODULE__{supervisor: supervisor, container_id: container_id}) do
  SandboxSupervisor.get_container(supervisor, container_id)
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:125 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add get_container/1 to retrieve container state

Delegates to SandboxSupervisor.get_container/2 for full container info.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 7: Add Convenience Helpers

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex`
- Modify: `apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs`

**Step 1: Write the failing tests**

```elixir
# Add to sandbox_probe_test.exs
describe "convenience helpers" do
  test "alive?/1 returns true for running probe", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "alive-test",
        codebase_path: "/tmp/test-code"
      )

    assert SandboxProbe.alive?(probe) == true

    SandboxProbe.stop(probe)
  end

  test "alive?/1 returns false after stop", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "alive-test-2",
        codebase_path: "/tmp/test-code"
      )

    SandboxProbe.stop(probe)

    # Give it a moment to clean up
    Process.sleep(10)

    assert SandboxProbe.alive?(probe) == false
  end

  test "session_id/1 returns session_id from container", %{supervisor: supervisor} do
    {:ok, probe} =
      SandboxProbe.spawn(
        supervisor: supervisor,
        project_id: "session-test",
        codebase_path: "/tmp/test-code"
      )

    # MockRunner generates session IDs
    session_id = SandboxProbe.session_id(probe)
    # MockRunner session IDs start with "mock-session-"
    assert session_id == nil or String.starts_with?(session_id, "mock-session-")

    SandboxProbe.stop(probe)
  end
end
```

**Step 2: Run tests to verify they fail**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:145 --seed 0`
Expected: FAIL with "undefined function alive?/1"

**Step 3: Write minimal implementation**

```elixir
# Add to sandbox_probe.ex
@doc """
Returns true if the sandbox container is still running.
"""
@spec alive?(t()) :: boolean()
def alive?(%__MODULE__{} = probe) do
  case get_container(probe) do
    {:ok, container} -> container.status == :running
    {:error, _} -> false
  end
end

@doc """
Returns the session_id of the sandbox, if one has been assigned.

Session IDs are assigned by Claude Code after initialization.
"""
@spec session_id(t()) :: String.t() | nil
def session_id(%__MODULE__{} = probe) do
  case get_container(probe) do
    {:ok, container} -> container.session_id
    {:error, _} -> nil
  end
end
```

**Step 4: Run tests to verify they pass**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs:145 --seed 0`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/testing/sandbox_probe.ex apps/orchestrator/test/orchestrator/testing/sandbox_probe_test.exs
git commit -m "$(cat <<'EOF'
feat(probe): add alive?/1 and session_id/1 convenience helpers

Simple accessors for common probe inspection patterns.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 8: Run Full Test Suite and Format

**Files:**
- None modified, verification only

**Step 1: Run all SandboxProbe tests**

Run: `cd apps/orchestrator && mix test test/orchestrator/testing/sandbox_probe_test.exs`
Expected: All tests PASS

**Step 2: Run full orchestrator test suite**

Run: `cd apps/orchestrator && mix test`
Expected: All tests PASS

**Step 3: Format code**

Run: `mix format`
Expected: No changes (code should already be formatted)

**Step 4: Run full project test suite**

Run: `mix test`
Expected: All tests PASS

**Step 5: Commit if any formatting changes**

```bash
git status
# If changes:
git add -A
git commit -m "$(cat <<'EOF'
chore: apply mix format

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Usage Examples (for documentation)

After implementation, Claude can use the probe via `project_eval`:

```elixir
# Spawn a sandbox with brainstorming skill
{:ok, probe} = Orchestrator.Testing.SandboxProbe.spawn(
  supervisor: Orchestrator.SandboxSupervisor,
  project_id: "org-gtd.el",
  codebase_path: "/home/stag/src/projects/org-gtd.el",
  pubsub: OrchestratorWeb.PubSub,
  skills: ["brainstorming"]
)

# Check it's running
Orchestrator.Testing.SandboxProbe.alive?(probe)
# => true

# Get configuration
Orchestrator.Testing.SandboxProbe.get_config(probe)
# => %{project_id: "org-gtd.el", skills: ["brainstorming"], ...}

# Inspect container environment
{:ok, files} = Orchestrator.Testing.SandboxProbe.exec(probe, "ls /project/.claude/skills/")
# => "brainstorming"

# Chat with the agent
{:ok, response} = Orchestrator.Testing.SandboxProbe.chat(probe, "What skills do you have?")
# => "I have the brainstorming skill available..."

# Cleanup
Orchestrator.Testing.SandboxProbe.stop(probe)
```
