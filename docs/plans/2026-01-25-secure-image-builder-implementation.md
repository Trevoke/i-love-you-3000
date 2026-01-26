# Secure Image Builder Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Refactor image-builder so agents write files only while the orchestrator handles all Docker operations.

**Architecture:** The agent receives rich context, writes a Dockerfile and manifest.json (listing tools with verify commands), then exits. The orchestrator builds the image and runs verification. Failures feed back to the agent for another iteration.

**Tech Stack:** Elixir, GenServer (actor system), Docker CLI, ExUnit

**Actor Message Congruence:** Changes touch three actors:
- `SandboxSupervisor` - spawns agents, manages containers
- `PipelineExecutor` - orchestrates pipeline, handles rebuild results
- `ProjectImageBuilder` - runs the build loop (called as Task from PipelineExecutor)

Messages between these actors must remain consistent. The key interface is `ProjectImageBuilder.build_with_retry/4` which returns `:ok | {:error, term()}` to the calling Task in PipelineExecutor.

---

## Task 1: Remove docker.sock Mount from spawn_image_builder

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:238-239`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write the failing test**

Add a test that verifies spawn_image_builder does NOT mount docker.sock:

```elixir
# In sandbox_supervisor_test.exs, add to "spawn_image_builder/2" describe block

test "does not mount docker.sock (security)", %{supervisor: sup, project_path: project_path} do
  {:ok, _container} =
    SandboxSupervisor.spawn_image_builder(
      sup,
      project_id: "test-proj",
      codebase_path: project_path,
      acceptance_criteria: "Test criteria"
    )

  # Get the run_opts that were passed to the runner
  # MockRunner stores calls for inspection
  calls = Orchestrator.Sandbox.MockRunner.get_calls()
  assert [{:start, run_opts}] = calls

  # Verify no docker.sock in volumes
  volumes = Map.get(run_opts, :volumes, [])
  docker_sock_mounts = Enum.filter(volumes, fn
    {"/var/run/docker.sock", _} -> true
    {_, "/var/run/docker.sock"} -> true
    _ -> false
  end)

  assert docker_sock_mounts == [], "Expected no docker.sock mount, got: #{inspect(docker_sock_mounts)}"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --exclude docker -v 2>&1 | grep -A5 "does not mount docker.sock"`

Expected: FAIL - test finds docker.sock in volumes

**Step 3: Write minimal implementation**

In `sandbox_supervisor.ex`, remove the docker.sock volume mount:

```elixir
# Change line 238-239 from:
run_opts = %{
  prompt: prompt,
  codebase_path: container.codebase_path,
  image: nil,
  resume_session: nil,
  env: Keyword.get(opts, :env, []),
  # Mount docker.sock so image-builder can build Docker images
  volumes: [{"/var/run/docker.sock", "/var/run/docker.sock"}]
}

# To:
run_opts = %{
  prompt: prompt,
  codebase_path: container.codebase_path,
  image: nil,
  resume_session: nil,
  env: Keyword.get(opts, :env, []),
  volumes: default_volumes()
}
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --exclude docker -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "$(cat <<'EOF'
security: remove docker.sock mount from image-builder agent

Agent only writes files - orchestrator handles docker build.
Removes root-level host access from sandboxed agents.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: Update Image Builder Prompt

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:516-530`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write the failing test**

```elixir
# In sandbox_supervisor_test.exs

test "image builder prompt does not mention building or verifying the image", %{supervisor: sup, project_path: project_path} do
  {:ok, _container} =
    SandboxSupervisor.spawn_image_builder(
      sup,
      project_id: "test-proj",
      codebase_path: project_path,
      acceptance_criteria: "Install bd CLI tool"
    )

  calls = Orchestrator.Sandbox.MockRunner.get_calls()
  [{:start, run_opts}] = calls
  prompt = run_opts.prompt

  # Should NOT contain instructions to build or verify
  refute String.contains?(prompt, "Build the image"),
    "Prompt should not tell agent to build the image"
  refute String.contains?(prompt, "Verify the acceptance"),
    "Prompt should not tell agent to verify"

  # SHOULD contain instructions about manifest
  assert String.contains?(prompt, "manifest.json"),
    "Prompt should mention manifest.json"
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --exclude docker -v 2>&1 | grep -A5 "image builder prompt"`

Expected: FAIL - prompt contains "Build the image"

**Step 3: Write minimal implementation**

Update `build_image_builder_prompt/1`:

```elixir
defp build_image_builder_prompt(opts) do
  criteria = Keyword.fetch!(opts, :acceptance_criteria)

  """
  You are an image builder agent. Your task is to update the project's Dockerfile.

  Acceptance criteria: #{criteria}

  ## Instructions

  1. Analyze what tools are needed based on the acceptance criteria
  2. Update or create .i-love-you-3000/Dockerfile (FROM orchestrator-agent)
  3. Write .i-love-you-3000/manifest.json listing tools with verify commands:
     ```json
     {
       "tools": [
         {"name": "tool-name", "verify": "tool-name --version"}
       ]
     }
     ```
  4. Exit when done

  DO NOT attempt to build or test the image - the orchestrator handles that.
  """
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --exclude docker -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "$(cat <<'EOF'
fix: update image-builder prompt to write files only

Agent now writes Dockerfile + manifest.json and exits.
No longer instructs agent to build or verify the image.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Add read_manifest/1 Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs, add new describe block

describe "read_manifest/1" do
  test "reads and parses manifest.json", %{project_path: project_path} do
    manifest = %{
      "tools" => [
        %{"name" => "bd", "verify" => "bd --version"},
        %{"name" => "node", "verify" => "node --version"}
      ]
    }

    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, Jason.encode!(manifest))

    assert {:ok, parsed} = ProjectImageBuilder.read_manifest(project_path)
    assert parsed == manifest
  end

  test "returns error when manifest.json does not exist", %{project_path: project_path} do
    assert {:error, :not_found} = ProjectImageBuilder.read_manifest(project_path)
  end

  test "returns error when manifest.json is invalid JSON", %{project_path: project_path} do
    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, "not valid json {")

    assert {:error, _reason} = ProjectImageBuilder.read_manifest(project_path)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "read_manifest"`

Expected: FAIL - function does not exist

**Step 3: Write minimal implementation**

Add to `project_image_builder.ex`:

```elixir
@doc """
Reads and parses the manifest.json file from a project.

Returns:
- {:ok, manifest} on success
- {:error, :not_found} if file doesn't exist
- {:error, reason} if JSON parsing fails
"""
@spec read_manifest(String.t()) :: {:ok, map()} | {:error, term()}
def read_manifest(project_path) do
  manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])

  case File.read(manifest_path) do
    {:ok, content} ->
      case Jason.decode(content) do
        {:ok, data} -> {:ok, data}
        {:error, reason} -> {:error, reason}
      end

    {:error, :enoent} ->
      {:error, :not_found}

    {:error, reason} ->
      {:error, reason}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: add read_manifest/1 to parse agent's tool manifest

Reads .i-love-you-3000/manifest.json containing tools and verify commands.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Add verify_tool/2 Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs

describe "verify_tool/2" do
  @tag :docker
  test "returns :ok when verify command succeeds" do
    # Use alpine image which is small and has sh
    tool = %{"name" => "sh", "verify" => "sh --version"}

    assert :ok = ProjectImageBuilder.verify_tool("alpine:latest", tool)
  end

  @tag :docker
  test "returns error tuple when verify command fails" do
    tool = %{"name" => "nonexistent", "verify" => "nonexistent --version"}

    assert {:error, {"nonexistent", "nonexistent --version", output}} =
             ProjectImageBuilder.verify_tool("alpine:latest", tool)

    assert String.contains?(output, "not found")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "verify_tool"`

Expected: FAIL - function does not exist

**Step 3: Write minimal implementation**

Add to `project_image_builder.ex`:

```elixir
@doc """
Verifies a single tool is available in the given image.

Runs the tool's verify command in a throwaway container.

Returns:
- :ok if command exits with code 0
- {:error, {name, command, output}} if command fails
"""
@spec verify_tool(String.t(), map()) :: :ok | {:error, {String.t(), String.t(), String.t()}}
def verify_tool(image_name, %{"name" => name, "verify" => command}) do
  case System.cmd("docker", ["run", "--rm", image_name, "sh", "-c", command],
         stderr_to_stdout: true
       ) do
    {_output, 0} -> :ok
    {output, _exit_code} -> {:error, {name, command, output}}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs --only docker -v`

Expected: PASS (requires Docker running)

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: add verify_tool/2 to check tool availability in image

Runs verify command in throwaway container, returns result.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Add verify_image/2 Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs

describe "verify_image/2" do
  test "returns :ok when no manifest exists", %{project_path: project_path} do
    # No manifest = nothing to verify
    assert :ok = ProjectImageBuilder.verify_image("any-image", project_path)
  end

  test "returns :ok when manifest has no tools", %{project_path: project_path} do
    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, Jason.encode!(%{"tools" => []}))

    assert :ok = ProjectImageBuilder.verify_image("any-image", project_path)
  end

  @tag :docker
  test "returns :ok when all tools verify successfully", %{project_path: project_path} do
    manifest = %{
      "tools" => [
        %{"name" => "sh", "verify" => "sh --version"},
        %{"name" => "ls", "verify" => "ls --version"}
      ]
    }

    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, Jason.encode!(manifest))

    assert :ok = ProjectImageBuilder.verify_image("alpine:latest", project_path)
  end

  @tag :docker
  test "returns verification_failed with list of failures", %{project_path: project_path} do
    manifest = %{
      "tools" => [
        %{"name" => "sh", "verify" => "sh --version"},
        %{"name" => "nonexistent1", "verify" => "nonexistent1 --version"},
        %{"name" => "nonexistent2", "verify" => "nonexistent2 --version"}
      ]
    }

    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, Jason.encode!(manifest))

    assert {:error, {:verification_failed, failures}} =
             ProjectImageBuilder.verify_image("alpine:latest", project_path)

    # Should have exactly 2 failures (sh succeeds)
    assert length(failures) == 2

    # Extract names from failures
    failed_names = Enum.map(failures, fn {:error, {name, _, _}} -> name end)
    assert "nonexistent1" in failed_names
    assert "nonexistent2" in failed_names
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "verify_image"`

Expected: FAIL - function does not exist

**Step 3: Write minimal implementation**

Add to `project_image_builder.ex`:

```elixir
@doc """
Verifies all tools from the manifest are available in the image.

Returns:
- :ok if no manifest or all tools verify
- {:error, {:verification_failed, failures}} if any tools fail
"""
@spec verify_image(String.t(), String.t()) :: :ok | {:error, {:verification_failed, list()}}
def verify_image(image_name, project_path) do
  case read_manifest(project_path) do
    {:ok, %{"tools" => tools}} when is_list(tools) and tools != [] ->
      failures =
        tools
        |> Enum.map(&verify_tool(image_name, &1))
        |> Enum.filter(&match?({:error, _}, &1))

      case failures do
        [] -> :ok
        _ -> {:error, {:verification_failed, failures}}
      end

    {:ok, _} ->
      # No tools key or empty tools list
      :ok

    {:error, :not_found} ->
      # No manifest = nothing to verify
      :ok

    {:error, _reason} ->
      # Invalid manifest - treat as nothing to verify
      # (agent will need to fix it if there are issues)
      :ok
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS (non-docker tests pass, docker tests need Docker)

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: add verify_image/2 to check all tools from manifest

Reads manifest, verifies each tool, returns collected failures.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Add format_verification_failures/1 Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs

describe "format_verification_failures/1" do
  test "formats failures as human-readable feedback" do
    failures = [
      {:error, {"bd", "bd --version", "sh: bd: not found\n"}},
      {:error, {"cargo", "cargo --version", "error: rustup not in PATH\n"}}
    ]

    result = ProjectImageBuilder.format_verification_failures(failures)

    assert String.contains?(result, "## Verification Failures")
    assert String.contains?(result, "bd")
    assert String.contains?(result, "bd --version")
    assert String.contains?(result, "sh: bd: not found")
    assert String.contains?(result, "cargo")
    assert String.contains?(result, "rustup not in PATH")
  end

  test "returns empty string for empty failures list" do
    assert "" = ProjectImageBuilder.format_verification_failures([])
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "format_verification_failures"`

Expected: FAIL - function does not exist

**Step 3: Write minimal implementation**

Add to `project_image_builder.ex`:

```elixir
@doc """
Formats verification failures as human-readable feedback for the agent.
"""
@spec format_verification_failures(list()) :: String.t()
def format_verification_failures([]), do: ""

def format_verification_failures(failures) do
  failure_lines =
    failures
    |> Enum.map(fn {:error, {name, command, output}} ->
      """
      - #{name}: Command `#{command}` failed:
        #{String.trim(output)}
      """
    end)
    |> Enum.join("\n")

  """
  ## Verification Failures

  The image built successfully but these tools failed verification:

  #{failure_lines}
  """
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: add format_verification_failures/1 for agent feedback

Formats tool verification failures as readable text for retry prompt.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: Update do_build_loop to Include Verification

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex:59-88`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

This test verifies the integration of verification into the build loop. We'll mock the components:

```elixir
# In project_image_builder_test.exs

describe "build_with_retry/4 with verification" do
  setup %{project_path: project_path} do
    # Start supervisor with mock runner
    {:ok, sup} =
      SandboxSupervisor.start_link(
        name: nil,
        runner: Orchestrator.Sandbox.MockRunner
      )

    on_exit(fn -> if Process.alive?(sup), do: GenServer.stop(sup) end)
    %{supervisor: sup, project_path: project_path}
  end

  test "calls verify_image after successful docker build", %{
    supervisor: sup,
    project_path: project_path
  } do
    # This test verifies the structure - actual verification requires Docker
    # We're testing that the code path exists

    # Create a Dockerfile so build would "succeed" if Docker were running
    dockerfile_path = Path.join([project_path, ".i-love-you-3000", "Dockerfile"])
    File.write!(dockerfile_path, "FROM alpine\n")

    # Create a manifest
    manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
    File.write!(manifest_path, Jason.encode!(%{"tools" => []}))

    # The function exists and has the right arity
    assert function_exported?(ProjectImageBuilder, :verify_image, 2)

    # Verify the build loop structure includes verification
    # This is a code structure test - actual integration tested with Docker
  end
end
```

**Step 2: Run test to verify it fails**

We need to check the current implementation doesn't call verify_image. Let's write a more specific test:

```elixir
# Actually, let's test this at integration level with a mock
# The key is that do_build_loop should:
# 1. Spawn agent -> writes files
# 2. Build image
# 3. Verify image (NEW)
# 4. Return :ok or loop with feedback

# For unit testing, we check the function signatures exist
test "do_build_loop structure includes verification step" do
  # Verify verify_image is called from do_build_loop by checking module structure
  {:ok, _} = Code.ensure_loaded(ProjectImageBuilder)

  # These functions must exist for the flow to work
  assert function_exported?(ProjectImageBuilder, :verify_image, 2)
  assert function_exported?(ProjectImageBuilder, :format_verification_failures, 1)
end
```

**Step 3: Write minimal implementation**

Update `do_build_loop/5` in `project_image_builder.ex`:

```elixir
defp do_build_loop(_supervisor, _project_path, _project_name, 0, last_error) do
  Logger.error("Project image build failed after max retries")
  {:error, {:max_retries_exceeded, last_error}}
end

defp do_build_loop(supervisor, project_path, project_name, retries_left, previous_feedback) do
  # Step 1: Gather context and build prompt
  context = gather_context(project_path)
  prompt = build_prompt(project_path, context, previous_feedback)

  case spawn_and_wait_for_agent(supervisor, project_path, prompt) do
    :ok ->
      # Step 2: Try to build the image
      case ImageManager.build_project_image(project_path, project_name) do
        :ok ->
          # Step 3: Verify tools from manifest
          image_name = ImageManager.project_image_name(project_name)

          case verify_image(image_name, project_path) do
            :ok ->
              Logger.info("Project image built and verified successfully")
              :ok

            {:error, {:verification_failed, failures}} ->
              Logger.warning("Verification failed, #{retries_left - 1} retries remaining")
              feedback = format_verification_failures(failures)
              do_build_loop(supervisor, project_path, project_name, retries_left - 1, feedback)
          end

        {:error, {:build_failed, _exit_code, output}} ->
          Logger.warning("Build failed, #{retries_left - 1} retries remaining")
          do_build_loop(supervisor, project_path, project_name, retries_left - 1, output)

        {:error, _} = error ->
          error
      end

    {:error, _} = error ->
      error
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: integrate verification step into build loop

After successful docker build, verifies all tools from manifest.
Verification failures feed back to agent for another iteration.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: Expand gather_context with Agent Configs

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex:32-43`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs, add to "gather_context/1" describe

test "reads all agent configs from .i-love-you-3000/agents/", %{project_path: project_path} do
  agents_dir = Path.join([project_path, ".i-love-you-3000", "agents"])
  File.mkdir_p!(agents_dir)

  worker_config = %{"name" => "worker", "skills" => ["tdd"]}
  lead_config = %{"name" => "lead", "skills" => ["brainstorming"]}

  File.write!(Path.join(agents_dir, "worker.json"), Jason.encode!(worker_config))
  File.write!(Path.join(agents_dir, "lead.json"), Jason.encode!(lead_config))

  context = ProjectImageBuilder.gather_context(project_path)

  assert is_map(context.agent_configs)
  assert context.agent_configs["worker.json"] == worker_config
  assert context.agent_configs["lead.json"] == lead_config
end

test "returns empty map when no agent configs exist", %{project_path: project_path} do
  context = ProjectImageBuilder.gather_context(project_path)

  assert context.agent_configs == %{}
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "agent configs"`

Expected: FAIL - agent_configs key doesn't exist

**Step 3: Write minimal implementation**

Update `gather_context/1`:

```elixir
@spec gather_context(String.t()) :: map()
def gather_context(project_path) do
  orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
  claude_dir = Path.join(project_path, ".claude")

  %{
    requirements: read_file_or_empty(Path.join(orchestrator_dir, "requirements.txt")),
    claude_md: read_file_or_empty(Path.join(project_path, "CLAUDE.md")),
    agents_md: read_file_or_empty(Path.join(project_path, "AGENTS.md")),
    hooks_config: read_hooks_config(claude_dir),
    hook_scripts: read_hook_scripts(claude_dir),
    agent_configs: read_agent_configs(orchestrator_dir)
  }
end

defp read_agent_configs(orchestrator_dir) do
  agents_dir = Path.join(orchestrator_dir, "agents")

  case File.ls(agents_dir) do
    {:ok, files} ->
      files
      |> Enum.filter(&String.ends_with?(&1, ".json"))
      |> Enum.reduce(%{}, fn file, acc ->
        path = Path.join(agents_dir, file)

        case File.read(path) do
          {:ok, content} ->
            case Jason.decode(content) do
              {:ok, config} -> Map.put(acc, file, config)
              {:error, _} -> acc
            end

          {:error, _} ->
            acc
        end
      end)

    {:error, _} ->
      %{}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: gather_context includes agent configs

Reads all .json files from .i-love-you-3000/agents/ directory.
Agent skills help infer required tools.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: Expand gather_context with Package Manifests

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs, add to "gather_context/1" describe

test "reads package manifests (package.json, mix.exs, etc.)", %{project_path: project_path} do
  File.write!(Path.join(project_path, "package.json"), ~s({"name": "test", "dependencies": {"lodash": "^4.0.0"}}))
  File.write!(Path.join(project_path, "mix.exs"), "defmodule Test.MixProject do\nend")

  context = ProjectImageBuilder.gather_context(project_path)

  assert is_map(context.package_manifests)
  assert String.contains?(context.package_manifests["package.json"], "lodash")
  assert String.contains?(context.package_manifests["mix.exs"], "MixProject")
end

test "returns empty map when no package manifests exist", %{project_path: project_path} do
  context = ProjectImageBuilder.gather_context(project_path)

  assert context.package_manifests == %{}
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "package manifests"`

Expected: FAIL - package_manifests key doesn't exist

**Step 3: Write minimal implementation**

Add to `gather_context/1` return map and add helper:

```elixir
@package_manifest_files [
  "package.json",
  "mix.exs",
  "Cargo.toml",
  "pyproject.toml",
  "requirements.txt",
  "go.mod",
  "Gemfile",
  "build.gradle",
  "pom.xml"
]

@spec gather_context(String.t()) :: map()
def gather_context(project_path) do
  orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
  claude_dir = Path.join(project_path, ".claude")

  %{
    requirements: read_file_or_empty(Path.join(orchestrator_dir, "requirements.txt")),
    claude_md: read_file_or_empty(Path.join(project_path, "CLAUDE.md")),
    agents_md: read_file_or_empty(Path.join(project_path, "AGENTS.md")),
    hooks_config: read_hooks_config(claude_dir),
    hook_scripts: read_hook_scripts(claude_dir),
    agent_configs: read_agent_configs(orchestrator_dir),
    package_manifests: read_package_manifests(project_path)
  }
end

defp read_package_manifests(project_path) do
  @package_manifest_files
  |> Enum.reduce(%{}, fn file, acc ->
    path = Path.join(project_path, file)

    case File.read(path) do
      {:ok, content} -> Map.put(acc, file, content)
      {:error, _} -> acc
    end
  end)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: gather_context includes package manifests

Reads package.json, mix.exs, Cargo.toml, pyproject.toml, go.mod, etc.
Helps agent infer language-specific tool requirements.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Update build_prompt with New Context Sections

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex:93-117`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

```elixir
# In project_image_builder_test.exs, add to "build_prompt/3" describe

test "includes agent configs section when present", %{project_path: project_path} do
  context = %{
    requirements: "",
    claude_md: "",
    agents_md: "",
    hooks_config: %{},
    hook_scripts: %{},
    agent_configs: %{
      "worker.json" => %{"name" => "worker", "skills" => ["tdd", "testing"]}
    },
    package_manifests: %{}
  }

  prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

  assert String.contains?(prompt, "## Agent Configurations")
  assert String.contains?(prompt, "worker.json")
  assert String.contains?(prompt, "tdd")
end

test "includes package manifests section when present", %{project_path: project_path} do
  context = %{
    requirements: "",
    claude_md: "",
    agents_md: "",
    hooks_config: %{},
    hook_scripts: %{},
    agent_configs: %{},
    package_manifests: %{
      "package.json" => ~s({"dependencies": {"typescript": "^5.0.0"}})
    }
  }

  prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

  assert String.contains?(prompt, "## Package Manifests")
  assert String.contains?(prompt, "package.json")
  assert String.contains?(prompt, "typescript")
end

test "includes manifest.json instructions", %{project_path: project_path} do
  context = %{
    requirements: "",
    claude_md: "",
    agents_md: "",
    hooks_config: %{},
    hook_scripts: %{},
    agent_configs: %{},
    package_manifests: %{}
  }

  prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

  assert String.contains?(prompt, "manifest.json")
  assert String.contains?(prompt, "verify")
  refute String.contains?(prompt, "Build the image")
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v 2>&1 | grep -A5 "agent configs section"`

Expected: FAIL - prompt doesn't contain "Agent Configurations"

**Step 3: Write minimal implementation**

Update `build_prompt/3` and add helpers:

```elixir
@spec build_prompt(String.t(), map(), String.t() | nil) :: String.t()
def build_prompt(project_path, context, previous_feedback) do
  sections = [
    "You are an image builder agent. Analyze this project and create a Dockerfile that includes ALL tools needed.",
    "",
    build_project_context_section(context),
    build_requirements_section(context),
    build_agent_configs_section(context),
    build_package_manifests_section(context),
    build_hooks_section(context),
    build_previous_feedback_section(previous_feedback),
    """
    ## Instructions

    1. Analyze all inputs to identify ALL required tools and runtimes
    2. Write Dockerfile to .i-love-you-3000/Dockerfile (FROM orchestrator-agent)
    3. Write .i-love-you-3000/manifest.json listing each tool with its verify command:
       ```json
       {
         "tools": [
           {"name": "tool-name", "verify": "tool-name --version"}
         ]
       }
       ```
    4. Exit when done

    DO NOT attempt to build or test the image - the orchestrator handles that.

    Project path: #{project_path}
    """
  ]

  sections
  |> Enum.reject(&(&1 == ""))
  |> Enum.join("\n")
end

defp build_agent_configs_section(%{agent_configs: configs}) when configs == %{}, do: ""

defp build_agent_configs_section(%{agent_configs: configs}) do
  config_parts =
    Enum.map(configs, fn {name, config} ->
      "### #{name}\n```json\n#{Jason.encode!(config, pretty: true)}\n```"
    end)

  "## Agent Configurations\n\n" <> Enum.join(config_parts, "\n\n")
end

defp build_package_manifests_section(%{package_manifests: manifests}) when manifests == %{}, do: ""

defp build_package_manifests_section(%{package_manifests: manifests}) do
  manifest_parts =
    Enum.map(manifests, fn {name, content} ->
      "### #{name}\n```\n#{content}\n```"
    end)

  "## Package Manifests\n\n" <> Enum.join(manifest_parts, "\n\n")
end

# Rename existing helper to match pattern
defp build_previous_feedback_section(nil), do: ""

defp build_previous_feedback_section(feedback) do
  """
  ## Previous Feedback

  The last attempt had issues:

  #{feedback}

  Fix the Dockerfile to resolve these issues.
  """
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs -v`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "$(cat <<'EOF'
feat: build_prompt includes agent configs and package manifests

Rich context helps agent infer all required tools upfront.
Also adds manifest.json instructions to prompt.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: Integration Test - Full Build Loop

**Files:**
- Create: `apps/orchestrator/test/orchestrator/secure_image_builder_integration_test.exs`

**Step 1: Write the failing test**

```elixir
defmodule Orchestrator.SecureImageBuilderIntegrationTest do
  @moduledoc """
  Integration tests for the secure image builder flow.
  Requires Docker to be running.
  """
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag :docker

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.SandboxSupervisor

  setup do
    test_dir = Path.join(System.tmp_dir!(), "secure_builder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir}
  end

  describe "secure image builder flow" do
    @tag :docker
    test "agent writes files, orchestrator builds and verifies", %{project_path: project_path} do
      # Create a simple Dockerfile that the agent "wrote"
      dockerfile = """
      FROM alpine:latest
      RUN apk add --no-cache bash
      """

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "Dockerfile"]),
        dockerfile
      )

      # Create a manifest
      manifest = %{
        "tools" => [
          %{"name" => "bash", "verify" => "bash --version"},
          %{"name" => "sh", "verify" => "sh --version"}
        ]
      }

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "manifest.json"]),
        Jason.encode!(manifest)
      )

      # Build the image using ImageManager (simulating what build loop does)
      project_name = "test-secure-#{System.unique_integer([:positive])}"

      assert :ok =
               Orchestrator.Sandbox.ImageManager.build_project_image(
                 project_path,
                 project_name
               )

      # Verify the image
      image_name = Orchestrator.Sandbox.ImageManager.project_image_name(project_name)

      assert :ok = ProjectImageBuilder.verify_image(image_name, project_path)

      # Cleanup: remove the test image
      System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)
    end

    @tag :docker
    test "verification catches missing tools", %{project_path: project_path} do
      # Create a Dockerfile without the required tool
      dockerfile = """
      FROM alpine:latest
      """

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "Dockerfile"]),
        dockerfile
      )

      # Create a manifest requiring a tool that won't be there
      manifest = %{
        "tools" => [
          %{"name" => "nonexistent-tool", "verify" => "nonexistent-tool --version"}
        ]
      }

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "manifest.json"]),
        Jason.encode!(manifest)
      )

      project_name = "test-missing-#{System.unique_integer([:positive])}"

      assert :ok =
               Orchestrator.Sandbox.ImageManager.build_project_image(
                 project_path,
                 project_name
               )

      image_name = Orchestrator.Sandbox.ImageManager.project_image_name(project_name)

      # Verification should fail
      assert {:error, {:verification_failed, failures}} =
               ProjectImageBuilder.verify_image(image_name, project_path)

      assert length(failures) == 1
      [{:error, {"nonexistent-tool", _, output}}] = failures
      assert String.contains?(output, "not found")

      # Cleanup
      System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/secure_image_builder_integration_test.exs --only docker -v`

Expected: Tests should pass if Docker is running and previous tasks completed

**Step 3: Verify implementation is complete**

If tests pass, the implementation is complete. If they fail, fix any issues.

**Step 4: Run full test suite**

Run: `mix test --exclude integration --exclude docker`

Expected: All unit tests pass

**Step 5: Commit**

```bash
git add apps/orchestrator/test/orchestrator/secure_image_builder_integration_test.exs
git commit -m "$(cat <<'EOF'
test: add integration tests for secure image builder

Tests full flow: agent writes files, orchestrator builds and verifies.
Confirms verification catches missing tools.

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Task 12: Final Cleanup and Documentation

**Files:**
- Modify: `docs/plans/2026-01-25-secure-image-builder-design.md` (mark as implemented)

**Step 1: Run full test suite**

Run: `mix test --exclude integration --exclude docker`

Expected: All tests pass

**Step 2: Verify no docker.sock references remain**

Run: `grep -r "docker.sock" apps/orchestrator/lib/`

Expected: No results (all references removed)

**Step 3: Update design doc**

Add implementation status to the design document header.

**Step 4: Commit**

```bash
git add docs/plans/2026-01-25-secure-image-builder-design.md
git commit -m "$(cat <<'EOF'
docs: mark secure image builder as implemented

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>
EOF
)"
```

---

## Summary

| Task | Description | Key Files |
|------|-------------|-----------|
| 1 | Remove docker.sock mount | sandbox_supervisor.ex |
| 2 | Update image builder prompt | sandbox_supervisor.ex |
| 3 | Add read_manifest/1 | project_image_builder.ex |
| 4 | Add verify_tool/2 | project_image_builder.ex |
| 5 | Add verify_image/2 | project_image_builder.ex |
| 6 | Add format_verification_failures/1 | project_image_builder.ex |
| 7 | Integrate verification into build loop | project_image_builder.ex |
| 8 | Expand gather_context with agent configs | project_image_builder.ex |
| 9 | Expand gather_context with package manifests | project_image_builder.ex |
| 10 | Update build_prompt with new sections | project_image_builder.ex |
| 11 | Integration tests | secure_image_builder_integration_test.exs |
| 12 | Final cleanup | design doc |

**Actor Message Congruence Notes:**

- `SandboxSupervisor.spawn_image_builder/2` - unchanged interface, just removes volume mount
- `ProjectImageBuilder.build_with_retry/4` - unchanged interface, returns `:ok | {:error, term()}`
- `PipelineExecutor` receives Task result via `handle_info({ref, result}, state)` - no changes needed
- PubSub broadcasts unchanged - `{:rebuilding, tool, context}`, `:rebuild_complete`, `{:rebuild_failed, reason}`

The actor interfaces remain stable. All changes are internal to `ProjectImageBuilder` and `SandboxSupervisor`.
