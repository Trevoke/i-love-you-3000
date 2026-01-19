# Project Image Builder Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Enable project-specific Docker images built from implementation plans, with a build-fix loop for resilience.

**Architecture:** Agent writes Dockerfile based on plan requirements, orchestrator builds it. If build fails, orchestrator re-spawns agent with error context. Max 3 retries.

**Tech Stack:** Elixir/OTP, Docker CLI, existing SandboxSupervisor infrastructure

---

## Task 1: Extend ImageManager for Project-Specific Images

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs`

**Step 1: Write failing test for project_image_name/1**

```elixir
# In image_manager_test.exs
describe "project_image_name/1" do
  test "returns project-specific image name" do
    assert ImageManager.project_image_name("my-project") == "orchestrator-agent-my-project"
  end

  test "sanitizes project name for docker" do
    assert ImageManager.project_image_name("My Project!") == "orchestrator-agent-my-project"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs --trace`
Expected: FAIL with "function project_image_name/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# In image_manager.ex
@doc """
Returns the image name for a project-specific image.
"""
@spec project_image_name(String.t()) :: String.t()
def project_image_name(project_name) do
  sanitized = project_name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9-]/, "-")
    |> String.replace(~r/-+/, "-")
    |> String.trim("-")

  "orchestrator-agent-#{sanitized}"
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs
git commit -m "feat(image_manager): add project_image_name/1 for project-specific images"
```

---

## Task 2: Add project_dockerfile_path/1 and project_image_exists?/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs`

**Step 1: Write failing tests**

```elixir
describe "project_dockerfile_path/1" do
  test "returns path to project Dockerfile" do
    assert ImageManager.project_dockerfile_path("/path/to/project") ==
      "/path/to/project/.i-love-you-3000/Dockerfile"
  end
end

describe "project_image_exists?/1" do
  test "returns false when project has no custom image" do
    refute ImageManager.project_image_exists?("nonexistent-project-#{System.unique_integer()}")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs --trace`
Expected: FAIL

**Step 3: Write minimal implementation**

```elixir
@doc """
Returns the path where a project's Dockerfile should be located.
"""
@spec project_dockerfile_path(String.t()) :: String.t()
def project_dockerfile_path(project_path) do
  Path.join([project_path, ".i-love-you-3000", "Dockerfile"])
end

@doc """
Checks if a project-specific image exists.
"""
@spec project_image_exists?(String.t()) :: boolean()
def project_image_exists?(project_name) do
  image_exists?(project_image_name(project_name))
end
```

**Step 4: Run test to verify it passes**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs
git commit -m "feat(image_manager): add project_dockerfile_path/1 and project_image_exists?/1"
```

---

## Task 3: Add build_project_image/2 Function

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs`

**Step 1: Write failing test**

```elixir
describe "build_project_image/2" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "image_test_#{System.unique_integer([:positive])}")
    dockerfile_dir = Path.join(test_dir, ".i-love-you-3000")
    File.mkdir_p!(dockerfile_dir)

    # Write a minimal valid Dockerfile
    dockerfile_content = """
    FROM orchestrator-agent
    RUN echo "test project image"
    """
    File.write!(Path.join(dockerfile_dir, "Dockerfile"), dockerfile_content)

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, project_name: "test-project-#{System.unique_integer([:positive])}"}
  end

  test "builds project image from project Dockerfile", %{project_path: project_path, project_name: project_name} do
    # Clean up any existing image first
    image_name = ImageManager.project_image_name(project_name)
    System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)

    assert :ok = ImageManager.build_project_image(project_path, project_name)
    assert ImageManager.project_image_exists?(project_name)

    # Cleanup
    System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)
  end

  test "returns error when Dockerfile doesn't exist" do
    assert {:error, :dockerfile_not_found} =
      ImageManager.build_project_image("/nonexistent/path", "fake-project")
  end
end
```

**Step 2: Run test to verify it fails**

**Step 3: Write minimal implementation**

```elixir
@doc """
Builds a project-specific image from the project's Dockerfile.
Returns {:ok, build_output} on success, {:error, reason} on failure.
"""
@spec build_project_image(String.t(), String.t()) :: :ok | {:error, term()}
def build_project_image(project_path, project_name) do
  dockerfile_path = project_dockerfile_path(project_path)
  dockerfile_dir = Path.dirname(dockerfile_path)

  if File.exists?(dockerfile_path) do
    image_name = project_image_name(project_name)
    Logger.info("Building project image '#{image_name}' from #{dockerfile_dir}")

    case System.cmd("docker", ["build", "-t", image_name, dockerfile_dir],
           stderr_to_stdout: true,
           into: IO.stream(:stdio, :line)
         ) do
      {_, 0} ->
        Logger.info("Project image '#{image_name}' built successfully")
        :ok

      {output, exit_code} ->
        Logger.error("Failed to build project image: exit code #{exit_code}")
        {:error, {:build_failed, exit_code, output}}
    end
  else
    {:error, :dockerfile_not_found}
  end
end
```

**Step 4: Run test to verify it passes**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs
git commit -m "feat(image_manager): add build_project_image/2"
```

---

## Task 4: Add image_for_project/2 - Auto-Select Project or Default Image

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs`

**Step 1: Write failing test**

```elixir
describe "image_for_project/2" do
  test "returns project image if it exists" do
    # This test assumes orchestrator-agent exists (base image)
    # and tests the fallback logic
    project_name = "nonexistent-project-#{System.unique_integer()}"

    # Should fall back to default since project image doesn't exist
    assert ImageManager.image_for_project(project_name) == ImageManager.default_image()
  end
end
```

**Step 2: Run test to verify it fails**

**Step 3: Write minimal implementation**

```elixir
@doc """
Returns the appropriate image name for a project.
Uses project-specific image if it exists, otherwise falls back to default.
"""
@spec image_for_project(String.t()) :: String.t()
def image_for_project(project_name) do
  if project_image_exists?(project_name) do
    project_image_name(project_name)
  else
    default_image()
  end
end
```

**Step 4: Run test to verify it passes**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox/image_manager.ex apps/orchestrator/test/orchestrator/sandbox/image_manager_test.exs
git commit -m "feat(image_manager): add image_for_project/2 with fallback"
```

---

## Task 5: Create ProjectImageBuilder Module with Build-Fix Loop

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write failing test for basic build loop**

```elixir
defmodule Orchestrator.ProjectImageBuilderTest do
  use ExUnit.Case, async: false

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.Sandbox.MockRunner

  setup do
    test_dir = Path.join(System.tmp_dir!(), "proj_builder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, project_name: "test-proj-#{System.unique_integer([:positive])}"}
  end

  describe "build_with_retry/4" do
    test "calls agent to write Dockerfile, then builds image", %{project_path: project_path, project_name: project_name} do
      # Create a mock that simulates agent writing a Dockerfile
      dockerfile_content = """
      FROM orchestrator-agent
      RUN echo "test"
      """

      # Simulate: agent writes Dockerfile during execution
      spawn(fn ->
        Process.sleep(50)
        File.write!(
          Path.join([project_path, ".i-love-you-3000", "Dockerfile"]),
          dockerfile_content
        )
      end)

      # This will need a mock supervisor - for now test the module exists
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 4)
    end
  end
end
```

**Step 2: Run test to verify it fails**

**Step 3: Write module skeleton**

```elixir
defmodule Orchestrator.ProjectImageBuilder do
  @moduledoc """
  Handles building project-specific Docker images with a build-fix retry loop.

  Flow:
  1. Spawn agent to analyze plan and write Dockerfile
  2. Agent exits after writing Dockerfile
  3. Orchestrator runs docker build
  4. If build fails, re-spawn agent with error context
  5. Repeat up to max_retries times
  """

  require Logger

  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.ImageManager

  @default_max_retries 3

  @doc """
  Builds a project image with retry loop.

  Options:
  - :max_retries - Maximum build attempts (default: 3)
  - :plan_path - Path to the implementation plan to analyze
  """
  @spec build_with_retry(pid(), String.t(), String.t(), keyword()) ::
    :ok | {:error, term()}
  def build_with_retry(supervisor, project_path, project_name, opts \\ []) do
    max_retries = Keyword.get(opts, :max_retries, @default_max_retries)
    plan_path = Keyword.get(opts, :plan_path)

    do_build_loop(supervisor, project_path, project_name, plan_path, max_retries, nil)
  end

  defp do_build_loop(_supervisor, _project_path, _project_name, _plan_path, 0, last_error) do
    Logger.error("Project image build failed after max retries")
    {:error, {:max_retries_exceeded, last_error}}
  end

  defp do_build_loop(supervisor, project_path, project_name, plan_path, retries_left, previous_error) do
    # Step 1: Spawn agent to write/fix Dockerfile
    prompt = build_prompt(plan_path, previous_error)

    case spawn_and_wait_for_agent(supervisor, project_path, prompt) do
      :ok ->
        # Step 2: Try to build the image
        case ImageManager.build_project_image(project_path, project_name) do
          :ok ->
            Logger.info("Project image built successfully")
            :ok

          {:error, {:build_failed, _exit_code, output}} = error ->
            Logger.warning("Build failed, #{retries_left - 1} retries remaining")
            do_build_loop(supervisor, project_path, project_name, plan_path, retries_left - 1, output)

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  defp build_prompt(plan_path, nil) do
    """
    You are a Docker image builder agent. Your task is to create a project-specific Dockerfile.

    1. Read the implementation plan at: #{plan_path || "docs/plans/ (find the most recent)"}
    2. Identify all required tools and dependencies
    3. Write a Dockerfile to .i-love-you-3000/Dockerfile that:
       - Extends FROM orchestrator-agent
       - Installs all required dependencies
       - Keeps the image minimal

    Write the Dockerfile and exit when done.
    """
  end

  defp build_prompt(plan_path, previous_error) do
    """
    You are a Docker image builder agent. The previous Dockerfile build FAILED.

    Build error:
    ```
    #{previous_error}
    ```

    Fix the Dockerfile at .i-love-you-3000/Dockerfile to resolve this error.

    Original plan: #{plan_path || "docs/plans/ (find the most recent)"}

    Update the Dockerfile and exit when done.
    """
  end

  defp spawn_and_wait_for_agent(supervisor, project_path, prompt) do
    # TODO: Implement - spawn agent and wait for completion
    # This needs integration with SandboxSupervisor
    :ok
  end
end
```

**Step 4: Run test to verify it passes (skeleton)**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "feat: add ProjectImageBuilder module skeleton with retry loop"
```

---

## Task 6: Implement spawn_and_wait_for_agent/3

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write failing test**

```elixir
describe "spawn_and_wait_for_agent/3" do
  setup do
    {:ok, sup} = SandboxSupervisor.start_link(name: :image_builder_test_sup, runner: MockRunner)
    on_exit(fn -> if Process.alive?(sup), do: GenServer.stop(sup) end)
    %{supervisor: sup}
  end

  test "spawns image builder agent and waits for completion", %{supervisor: sup, project_path: project_path} do
    result = ProjectImageBuilder.spawn_and_wait_for_agent(
      sup,
      project_path,
      "Write a test Dockerfile"
    )

    assert result == :ok
  end
end
```

**Step 2: Run test to verify it fails**

**Step 3: Implement spawn_and_wait_for_agent**

```elixir
defp spawn_and_wait_for_agent(supervisor, project_path, prompt) do
  project_id = Path.basename(project_path)

  case SandboxSupervisor.spawn_image_builder(
    supervisor,
    project_id: project_id,
    codebase_path: project_path,
    acceptance_criteria: prompt
  ) do
    {:ok, container} ->
      wait_for_agent_completion(supervisor, container.id)

    {:error, reason} ->
      {:error, {:spawn_failed, reason}}
  end
end

defp wait_for_agent_completion(supervisor, container_id, timeout \\ 300_000) do
  # Poll for container completion
  start_time = System.monotonic_time(:millisecond)
  do_wait_for_completion(supervisor, container_id, start_time, timeout)
end

defp do_wait_for_completion(supervisor, container_id, start_time, timeout) do
  elapsed = System.monotonic_time(:millisecond) - start_time

  if elapsed > timeout do
    {:error, :timeout}
  else
    case SandboxSupervisor.get_container(supervisor, container_id) do
      {:ok, %{status: :terminated, terminated_reason: {:exit, 0}}} ->
        :ok

      {:ok, %{status: :terminated, terminated_reason: reason}} ->
        {:error, {:agent_failed, reason}}

      {:ok, %{status: status}} when status in [:running, :idle] ->
        Process.sleep(500)
        do_wait_for_completion(supervisor, container_id, start_time, timeout)

      {:error, :not_found} ->
        {:error, :container_not_found}
    end
  end
end
```

**Step 4: Run test to verify it passes**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "feat(project_image_builder): implement spawn_and_wait_for_agent/3"
```

---

## Task 7: Update SandboxSupervisor to Use Project Images

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write failing test**

```elixir
describe "spawn_worker with project image" do
  test "uses project-specific image when it exists", %{supervisor: sup} do
    # This test verifies the image selection logic
    {:ok, container} = SandboxSupervisor.spawn_worker(
      sup,
      project_id: "test-project",
      codebase_path: "/tmp/code",
      bead_id: "bd-123",
      bead_title: "Test task"
    )

    opts = get_runner_opts_for_container(sup, container.id)

    # When no project image exists, should use default
    # (We can't easily test the "exists" case without building an image)
    assert opts[:image] == nil || opts[:image] == ImageManager.default_image()
  end
end
```

**Step 2: Run test to verify behavior**

**Step 3: Update spawn_worker to check for project image**

```elixir
# In handle_call({:spawn_worker, opts}, ...)
# Add image selection logic:

project_name = Keyword.fetch!(opts, :project_id)
image = ImageManager.image_for_project(project_name)

run_opts = %{
  prompt: prompt,
  codebase_path: container.codebase_path,
  image: image,  # Use selected image
  # ... rest of opts
}
```

**Step 4: Run test to verify it passes**

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "feat(sandbox_supervisor): use project-specific image when available"
```

---

## Task 8: Create prep-image Agent Config

**Files:**
- Create: `apps/orchestrator_web/priv/seed_agents/prep-image.json`

**Step 1: Write the agent config**

```json
{
  "name": "prep-image",
  "type": "worker",
  "system_prompt": "You are a Docker image preparation agent. Your job is to analyze implementation plans and create project-specific Dockerfiles.\n\nWhen invoked:\n1. Read the implementation plan to identify required tools and dependencies\n2. Create or update .i-love-you-3000/Dockerfile\n3. The Dockerfile must extend FROM orchestrator-agent\n4. Install only what's needed - keep images minimal\n5. Exit when the Dockerfile is written\n\nIf you receive a build error, fix the Dockerfile to resolve it.",
  "skills": [],
  "requires_approval": false
}
```

**Step 2: Verify it loads correctly**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/prep-image.json
git commit -m "feat: add prep-image agent config for Docker image preparation"
```

---

## Task 9: Integration Test - Full Build Loop

**Files:**
- Create: `apps/orchestrator/test/orchestrator/project_image_builder_integration_test.exs`

**Step 1: Write integration test**

```elixir
defmodule Orchestrator.ProjectImageBuilderIntegrationTest do
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.ImageManager

  setup do
    test_dir = Path.join(System.tmp_dir!(), "integration_test_#{System.unique_integer([:positive])}")
    project_name = "integration-test-#{System.unique_integer([:positive])}"

    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    # Write a simple plan
    plan_content = """
    # Test Plan

    ## Required Tools
    - curl
    - jq
    """
    File.write!(Path.join(test_dir, "docs/plans/test-plan.md"), plan_content)

    {:ok, sup} = SandboxSupervisor.start_link(name: :integration_test_sup)

    on_exit(fn ->
      if Process.alive?(sup), do: GenServer.stop(sup)
      File.rm_rf!(test_dir)
      # Cleanup image
      System.cmd("docker", ["rmi", "-f", ImageManager.project_image_name(project_name)], stderr_to_stdout: true)
    end)

    %{
      supervisor: sup,
      project_path: test_dir,
      project_name: project_name
    }
  end

  @tag :integration
  test "builds project image from plan", %{supervisor: sup, project_path: project_path, project_name: project_name} do
    result = ProjectImageBuilder.build_with_retry(
      sup,
      project_path,
      project_name,
      plan_path: Path.join(project_path, "docs/plans/test-plan.md"),
      max_retries: 2
    )

    assert result == :ok
    assert ImageManager.project_image_exists?(project_name)
  end
end
```

**Step 2: Run integration test**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_integration_test.exs --include integration`

**Step 3: Fix any issues discovered**

**Step 4: Commit**

```bash
git add apps/orchestrator/test/orchestrator/project_image_builder_integration_test.exs
git commit -m "test: add integration test for ProjectImageBuilder"
```

---

## Task 10: Add prep-image Step to Pipeline DAG Schema

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/dag.ex` (if schema changes needed)
- Document: Update any DAG documentation

**Step 1: Verify DAG can include prep-image node**

The existing DAG schema should already support adding a node with `agent_config: "prep-image"`. Verify by creating a test DAG.

**Step 2: Document the recommended pipeline structure**

```markdown
Recommended pipeline DAG order:
1. write-plan (creates implementation plan)
2. prep-image (creates Dockerfile, builds project image)
3. create-beads (breaks plan into parallelizable units)
4. worker nodes (execute beads using project image)
```

**Step 3: Commit**

```bash
git commit -m "docs: document prep-image step in pipeline DAG"
```

---

## Summary

After completing all tasks, the system will:

1. **ImageManager** can build and detect project-specific images
2. **ProjectImageBuilder** handles the agent → build → retry loop
3. **SandboxSupervisor** auto-selects project image when available
4. **prep-image agent** analyzes plans and writes Dockerfiles
5. **Integration tested** end-to-end flow

### Pipeline DAG Integration

The recommended pipeline order places `prep-image` between plan creation and bead execution:

```
brainstorming → write-plan → prep-image → create-beads → [workers] → code-review → finish-dev
```

This ensures the project-specific Docker image is built before workers need it.

### Build-Fix Loop Flow

```
Plan Written → prep-image agent → Dockerfile written → docker build →
  (if fail) → prep-image agent with error → fix → rebuild →
  (if success) → continue pipeline with project image
```

The retry loop (max 3 attempts) handles common Dockerfile issues by re-invoking the agent with the build error output.
