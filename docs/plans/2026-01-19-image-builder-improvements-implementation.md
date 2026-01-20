# Image Builder Improvements Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Enable the image builder to automatically discover and install project dependencies from hooks, CLAUDE.md, AGENTS.md, and a requirements.txt file, with fail-fast agents that report missing tools.

**Architecture:** The image builder agent receives rich context from multiple project files. Worker agents report missing tools via their output file. The orchestrator detects these reports and triggers image rebuilds with updated context.

**Tech Stack:** Elixir, ExUnit, Phoenix PubSub

---

## Task 1: Seed requirements.txt on Project Setup

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web/seeder.ex:19-46`
- Test: `apps/orchestrator_web/test/orchestrator_web/seeder_test.exs`

**Step 1: Write the failing test**

Create the test file:

```elixir
# apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
defmodule OrchestratorWeb.SeederTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.Seeder

  setup do
    test_dir = Path.join(System.tmp_dir!(), "seeder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(test_dir)
    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  describe "seed/1" do
    test "creates requirements.txt with header comment", %{project_path: project_path} do
      Seeder.seed(project_path)

      req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])
      assert File.exists?(req_path)

      content = File.read!(req_path)
      assert String.contains?(content, "# Project Requirements")
      assert String.contains?(content, "# Add tools and runtimes needed")
    end

    test "does not overwrite existing requirements.txt", %{project_path: project_path} do
      orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
      File.mkdir_p!(orchestrator_dir)

      req_path = Path.join(orchestrator_dir, "requirements.txt")
      File.write!(req_path, "# Custom requirements\nemacs\n")

      Seeder.seed(project_path)

      content = File.read!(req_path)
      assert content == "# Custom requirements\nemacs\n"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --trace`

Expected: FAIL - requirements.txt not created

**Step 3: Write minimal implementation**

Update `apps/orchestrator_web/lib/orchestrator_web/seeder.ex`:

```elixir
defp do_seed(project_path) do
  orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
  skills_dir = Path.join(orchestrator_dir, "skills")
  agents_dir = Path.join(orchestrator_dir, "agents")

  File.mkdir_p!(skills_dir)
  File.mkdir_p!(agents_dir)

  # Copy seed skills
  seed_skills_path = Application.app_dir(:orchestrator_web, @seed_skills_dir)
  copy_seed_files(seed_skills_path, skills_dir)

  # Copy seed agent configs
  seed_agents_path = Application.app_dir(:orchestrator_web, @seed_agents_dir)
  copy_seed_files(seed_agents_path, agents_dir)

  # Copy seed DAG if none exists
  dag_path = Path.join(orchestrator_dir, "dag.json")

  unless File.exists?(dag_path) do
    seed_dag_path = Application.app_dir(:orchestrator_web, @seed_dag)

    if File.exists?(seed_dag_path) do
      File.cp!(seed_dag_path, dag_path)
    end
  end

  # Create requirements.txt if none exists
  req_path = Path.join(orchestrator_dir, "requirements.txt")

  unless File.exists?(req_path) do
    File.write!(req_path, """
    # Project Requirements
    #
    # Add tools and runtimes needed by your project here.
    # The image builder agent reads this file when creating the Docker image.
    #
    # Format: one tool per line, optional comment with reason
    # Example:
    #   python3 (for validation hooks)
    #   emacs (for elisp syntax checking)
    #
    """)
  end

  :ok
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/seeder_test.exs --trace`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web/seeder.ex apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
git commit -m "feat(seeder): create requirements.txt on project setup"
```

---

## Task 2: Add Context Gathering Functions to ProjectImageBuilder

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`:

```elixir
describe "gather_context/1" do
  test "reads requirements.txt if it exists", %{project_path: project_path} do
    req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])
    File.write!(req_path, "# Requirements\nemacs\npython3\n")

    context = ProjectImageBuilder.gather_context(project_path)

    assert context.requirements == "# Requirements\nemacs\npython3\n"
  end

  test "returns empty string for missing requirements.txt", %{project_path: project_path} do
    context = ProjectImageBuilder.gather_context(project_path)

    assert context.requirements == ""
  end

  test "reads CLAUDE.md if it exists", %{project_path: project_path} do
    File.write!(Path.join(project_path, "CLAUDE.md"), "# Project info\nUses Emacs.\n")

    context = ProjectImageBuilder.gather_context(project_path)

    assert context.claude_md == "# Project info\nUses Emacs.\n"
  end

  test "reads AGENTS.md if it exists", %{project_path: project_path} do
    File.write!(Path.join(project_path, "AGENTS.md"), "# Agent config\nNeeds python.\n")

    context = ProjectImageBuilder.gather_context(project_path)

    assert context.agents_md == "# Agent config\nNeeds python.\n"
  end

  test "reads Claude hooks settings", %{project_path: project_path} do
    claude_dir = Path.join(project_path, ".claude")
    File.mkdir_p!(claude_dir)
    settings = %{"hooks" => %{"pre_tool_use" => [%{"command" => "python3 validate.py"}]}}
    File.write!(Path.join(claude_dir, "settings.json"), Jason.encode!(settings))

    context = ProjectImageBuilder.gather_context(project_path)

    assert context.hooks_config == settings["hooks"]
  end

  test "reads hook script contents", %{project_path: project_path} do
    hooks_dir = Path.join([project_path, ".claude", "hooks"])
    File.mkdir_p!(hooks_dir)
    File.write!(Path.join(hooks_dir, "validate.py"), "#!/usr/bin/env python3\nimport emacs")

    context = ProjectImageBuilder.gather_context(project_path)

    assert %{"validate.py" => "#!/usr/bin/env python3\nimport emacs"} = context.hook_scripts
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs::"gather_context" --trace`

Expected: FAIL - function gather_context/1 is undefined

**Step 3: Write minimal implementation**

Add to `apps/orchestrator/lib/orchestrator/project_image_builder.ex`:

```elixir
@doc """
Gathers all context files needed by the image builder agent.

Returns a map with:
- requirements: contents of .i-love-you-3000/requirements.txt
- claude_md: contents of CLAUDE.md
- agents_md: contents of AGENTS.md
- hooks_config: hooks section from .claude/settings.json
- hook_scripts: map of filename => content for all files in .claude/hooks/
"""
@spec gather_context(String.t()) :: map()
def gather_context(project_path) do
  orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
  claude_dir = Path.join(project_path, ".claude")

  %{
    requirements: read_file_or_empty(Path.join(orchestrator_dir, "requirements.txt")),
    claude_md: read_file_or_empty(Path.join(project_path, "CLAUDE.md")),
    agents_md: read_file_or_empty(Path.join(project_path, "AGENTS.md")),
    hooks_config: read_hooks_config(claude_dir),
    hook_scripts: read_hook_scripts(claude_dir)
  }
end

defp read_file_or_empty(path) do
  case File.read(path) do
    {:ok, content} -> content
    {:error, _} -> ""
  end
end

defp read_hooks_config(claude_dir) do
  settings_path = Path.join(claude_dir, "settings.json")

  case File.read(settings_path) do
    {:ok, content} ->
      case Jason.decode(content) do
        {:ok, %{"hooks" => hooks}} -> hooks
        _ -> %{}
      end

    {:error, _} ->
      %{}
  end
end

defp read_hook_scripts(claude_dir) do
  hooks_dir = Path.join(claude_dir, "hooks")

  case File.ls(hooks_dir) do
    {:ok, files} ->
      files
      |> Enum.filter(&File.regular?(Path.join(hooks_dir, &1)))
      |> Map.new(fn file ->
        {file, File.read!(Path.join(hooks_dir, file))}
      end)

    {:error, _} ->
      %{}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs::"gather_context" --trace`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "feat(image-builder): add gather_context/1 for rich context assembly"
```

---

## Task 3: Update Image Builder Prompt with Rich Context

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_image_builder.ex:67-97`
- Test: `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/project_image_builder_test.exs`:

```elixir
describe "build_prompt/3" do
  test "includes requirements.txt content", %{project_path: project_path} do
    context = %{
      requirements: "emacs\npython3\n",
      claude_md: "",
      agents_md: "",
      hooks_config: %{},
      hook_scripts: %{}
    }

    prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

    assert String.contains?(prompt, "## Explicit Requirements")
    assert String.contains?(prompt, "emacs")
    assert String.contains?(prompt, "python3")
  end

  test "includes CLAUDE.md content when present", %{project_path: project_path} do
    context = %{
      requirements: "",
      claude_md: "This is an Emacs package.",
      agents_md: "",
      hooks_config: %{},
      hook_scripts: %{}
    }

    prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

    assert String.contains?(prompt, "## Project Context")
    assert String.contains?(prompt, "This is an Emacs package.")
  end

  test "includes hooks config and scripts", %{project_path: project_path} do
    context = %{
      requirements: "",
      claude_md: "",
      agents_md: "",
      hooks_config: %{"pre_tool_use" => [%{"command" => "python3 validate.py"}]},
      hook_scripts: %{"validate.py" => "import subprocess\nsubprocess.run(['emacs'])"}
    }

    prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

    assert String.contains?(prompt, "## Claude Hooks Config")
    assert String.contains?(prompt, "python3 validate.py")
    assert String.contains?(prompt, "## Hook Scripts")
    assert String.contains?(prompt, "import subprocess")
  end

  test "includes previous error when present", %{project_path: project_path} do
    context = %{requirements: "", claude_md: "", agents_md: "", hooks_config: %{}, hook_scripts: %{}}
    error = "E: Package 'emacs' has no installation candidate"

    prompt = ProjectImageBuilder.build_prompt(project_path, context, error)

    assert String.contains?(prompt, "## Previous Error")
    assert String.contains?(prompt, "E: Package 'emacs' has no installation candidate")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs::"build_prompt" --trace`

Expected: FAIL - build_prompt/3 doesn't exist or doesn't include context sections

**Step 3: Write minimal implementation**

Replace `build_prompt/2` functions in `apps/orchestrator/lib/orchestrator/project_image_builder.ex`:

```elixir
@doc """
Builds the prompt for the image builder agent with rich context.
"""
@spec build_prompt(String.t(), map(), String.t() | nil) :: String.t()
def build_prompt(project_path, context, previous_error) do
  sections = [
    "You are a Docker image builder. Create a Dockerfile for this project.",
    "",
    build_project_context_section(context),
    build_requirements_section(context),
    build_hooks_section(context),
    build_previous_error_section(previous_error),
    """
    ## Instructions
    1. Analyze all inputs to identify required tools and runtimes
    2. Write Dockerfile to .i-love-you-3000/Dockerfile (FROM orchestrator-agent)
    3. If you discovered new dependencies, update requirements.txt
    4. Keep the image minimal - only what's needed
    5. Exit when done

    Project path: #{project_path}
    """
  ]

  sections
  |> Enum.reject(&(&1 == ""))
  |> Enum.join("\n")
end

defp build_project_context_section(%{claude_md: claude_md, agents_md: agents_md}) do
  parts = []

  parts =
    if claude_md != "" do
      parts ++ ["### CLAUDE.md\n#{claude_md}"]
    else
      parts
    end

  parts =
    if agents_md != "" do
      parts ++ ["### AGENTS.md\n#{agents_md}"]
    else
      parts
    end

  if parts != [] do
    "## Project Context\n\n" <> Enum.join(parts, "\n\n")
  else
    ""
  end
end

defp build_requirements_section(%{requirements: ""}) do
  "## Explicit Requirements\n\nNo requirements.txt found. Create one if you discover dependencies."
end

defp build_requirements_section(%{requirements: requirements}) do
  """
  ## Explicit Requirements
  ```
  #{requirements}
  ```
  """
end

defp build_hooks_section(%{hooks_config: config, hook_scripts: scripts})
     when config == %{} and scripts == %{} do
  ""
end

defp build_hooks_section(%{hooks_config: config, hook_scripts: scripts}) do
  parts = ["## Claude Hooks Config"]

  parts =
    if config != %{} do
      parts ++ ["```json\n#{Jason.encode!(config, pretty: true)}\n```"]
    else
      parts
    end

  parts =
    if scripts != %{} do
      script_parts =
        Enum.map(scripts, fn {name, content} ->
          "### #{name}\n```\n#{content}\n```"
        end)

      parts ++ ["## Hook Scripts\n"] ++ script_parts
    else
      parts
    end

  Enum.join(parts, "\n\n")
end

defp build_previous_error_section(nil), do: ""

defp build_previous_error_section(error) do
  """
  ## Previous Error
  The last build attempt FAILED with:
  ```
  #{error}
  ```
  Fix the Dockerfile to resolve this error.
  """
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs::"build_prompt" --trace`

Expected: PASS

**Step 5: Update build_with_retry to use new prompt function**

Modify `do_build_loop/6` in `apps/orchestrator/lib/orchestrator/project_image_builder.ex`:

```elixir
defp do_build_loop(supervisor, project_path, project_name, plan_path, retries_left, previous_error) do
  # Step 1: Gather context and build prompt
  context = gather_context(project_path)
  prompt = build_prompt(project_path, context, previous_error)

  case spawn_and_wait_for_agent(supervisor, project_path, prompt) do
    # ... rest unchanged
```

Remove the old `build_prompt/2` functions (the ones that took `plan_path` as first arg).

**Step 6: Run full test suite**

Run: `mix test apps/orchestrator/test/orchestrator/project_image_builder_test.exs --trace`

Expected: PASS

**Step 7: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/project_image_builder.ex apps/orchestrator/test/orchestrator/project_image_builder_test.exs
git commit -m "feat(image-builder): use rich context in image builder prompt"
```

---

## Task 4: Add Fail-Fast Instruction to Worker Prompt

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:346-356`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`:

```elixir
describe "build_worker_prompt/2" do
  test "includes fail-fast instruction for missing tools" do
    opts = [bead_id: "test-bead", bead_title: "Test Task"]
    prompt = SandboxSupervisor.build_worker_prompt(opts, "")

    assert String.contains?(prompt, "missing_tool")
    assert String.contains?(prompt, "\"error\": \"missing_tool\"")
    assert String.contains?(prompt, "fail fast")
  end

  test "includes context prompt when provided" do
    opts = [bead_id: "test-bead", bead_title: "Test Task"]
    context = "[Pipeline context]\nDesign doc: foo.md\n"

    prompt = SandboxSupervisor.build_worker_prompt(opts, context)

    assert String.contains?(prompt, "[Pipeline context]")
    assert String.contains?(prompt, "Design doc: foo.md")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs::"build_worker_prompt" --trace`

Expected: FAIL - prompt doesn't contain fail-fast instruction

**Step 3: Write minimal implementation**

Update `build_worker_prompt/2` in `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`:

```elixir
@doc """
Builds the prompt for a worker agent, including fail-fast instructions.
"""
def build_worker_prompt(opts, context_prompt \\ "") do
  bead_id = Keyword.fetch!(opts, :bead_id)
  bead_title = Keyword.get(opts, :bead_title, "")

  """
  #{context_prompt}You are a worker agent. Your task is to complete bead #{bead_id}: #{bead_title}

  Use the beads CLI to update your progress and mark the bead complete when done.

  ## Missing Tool Protocol

  If a tool or command you need is not available (command not found, module not installed, etc.),
  immediately stop and report the failure. Write to your output file:

  ```json
  {
    "status": "failed",
    "error": "missing_tool",
    "tool": "<the missing tool/command>",
    "context": "<what you were trying to do>"
  }
  ```

  Then exit. The orchestrator will install the missing dependency and retry.
  Do not attempt workarounds - fail fast so the environment can be fixed.
  """
end
```

Make the function public by changing `defp` to `def`.

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs::"build_worker_prompt" --trace`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "feat(sandbox): add fail-fast missing_tool instruction to worker prompt"
```

---

## Task 5: Add Missing Tool Detection in PipelineExecutor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`:

```elixir
describe "detect_missing_tool/1" do
  test "detects missing_tool error in node output" do
    output = %{
      "status" => "failed",
      "error" => "missing_tool",
      "tool" => "emacs",
      "context" => "running elisp validation"
    }

    result = PipelineExecutor.detect_missing_tool(output)

    assert {:missing_tool, "emacs", "running elisp validation"} = result
  end

  test "returns nil for successful output" do
    output = %{"status" => "completed", "result" => "ok"}

    result = PipelineExecutor.detect_missing_tool(output)

    assert result == nil
  end

  test "returns nil for other errors" do
    output = %{"status" => "failed", "error" => "syntax_error"}

    result = PipelineExecutor.detect_missing_tool(output)

    assert result == nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"detect_missing_tool" --trace`

Expected: FAIL - function detect_missing_tool/1 is undefined

**Step 3: Write minimal implementation**

Add to `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`:

```elixir
@doc """
Checks node output for a missing_tool error report.

Returns:
- {:missing_tool, tool_name, context} if a missing tool was reported
- nil otherwise
"""
@spec detect_missing_tool(map()) :: {:missing_tool, String.t(), String.t()} | nil
def detect_missing_tool(%{"error" => "missing_tool", "tool" => tool, "context" => context}) do
  {:missing_tool, tool, context}
end

def detect_missing_tool(%{"error" => "missing_tool", "tool" => tool}) do
  {:missing_tool, tool, ""}
end

def detect_missing_tool(_output), do: nil
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"detect_missing_tool" --trace`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add detect_missing_tool/1 for fail-fast detection"
```

---

## Task 6: Integrate Missing Tool Rebuild Loop

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`:

```elixir
describe "handle_missing_tool/2" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "pipeline_missing_tool_#{System.unique_integer([:positive])}")
    orchestrator_dir = Path.join(test_dir, ".i-love-you-3000")
    File.mkdir_p!(orchestrator_dir)

    # Create a minimal requirements.txt
    File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  test "appends missing tool to requirements.txt", %{project_path: project_path} do
    state = %{project_path: project_path}
    missing_info = {:missing_tool, "emacs", "running elisp validation"}

    PipelineExecutor.handle_missing_tool(state, missing_info)

    req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])
    content = File.read!(req_path)
    assert String.contains?(content, "emacs")
    assert String.contains?(content, "running elisp validation")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"handle_missing_tool" --trace`

Expected: FAIL - function handle_missing_tool/2 is undefined

**Step 3: Write minimal implementation**

Add to `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`:

```elixir
@doc """
Handles a missing tool report by updating requirements.txt and triggering rebuild.

This function:
1. Appends the missing tool to requirements.txt with context
2. Returns :rebuild_required to signal the caller to trigger image rebuild
"""
@spec handle_missing_tool(map(), {:missing_tool, String.t(), String.t()}) :: :rebuild_required
def handle_missing_tool(%{project_path: project_path}, {:missing_tool, tool, context}) do
  req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])

  # Read existing content
  existing = case File.read(req_path) do
    {:ok, content} -> content
    {:error, _} -> "# Requirements\n"
  end

  # Append the missing tool with context
  comment = if context != "", do: " (#{context})", else: ""
  new_line = "\n# Auto-discovered (missing at runtime)\n#{tool}#{comment}\n"

  # Write back
  File.write!(req_path, existing <> new_line)

  :rebuild_required
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"handle_missing_tool" --trace`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): add handle_missing_tool/2 to update requirements.txt"
```

---

## Task 7: Wire Missing Tool Detection into Agent Completion Flow

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex:247-272`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

Add integration test to `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`:

```elixir
describe "missing tool flow integration" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "pipeline_mt_flow_#{System.unique_integer([:positive])}")
    orchestrator_dir = Path.join(test_dir, ".i-love-you-3000")
    outputs_dir = Path.join(orchestrator_dir, "pipeline-outputs")
    File.mkdir_p!(outputs_dir)

    # Create requirements.txt
    File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")

    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir, outputs_dir: outputs_dir}
  end

  test "detects missing_tool from node output file and updates requirements", %{
    project_path: project_path,
    outputs_dir: outputs_dir
  } do
    # Write a missing_tool output file
    output = %{
      "status" => "failed",
      "error" => "missing_tool",
      "tool" => "prettier",
      "context" => "formatting code"
    }

    File.write!(Path.join(outputs_dir, "format-node.json"), Jason.encode!(output))

    # Read and detect
    {:ok, node_output} = PipelineExecutor.read_node_output(project_path, "format-node")

    case PipelineExecutor.detect_missing_tool(node_output) do
      {:missing_tool, _, _} = missing_info ->
        result = PipelineExecutor.handle_missing_tool(%{project_path: project_path}, missing_info)
        assert result == :rebuild_required

      nil ->
        flunk("Expected missing_tool to be detected")
    end

    # Verify requirements.txt was updated
    req_content = File.read!(Path.join([project_path, ".i-love-you-3000", "requirements.txt"]))
    assert String.contains?(req_content, "prettier")
  end
end
```

**Step 2: Run test to verify it passes (it should already pass)**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"missing tool flow integration" --trace`

Expected: PASS (the pieces are already built)

**Step 3: Update capture_node_output to check for missing tools**

Modify `capture_node_output/1` in `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`:

```elixir
defp capture_node_output(state) do
  case read_node_output(state.project_path, state.current_node) do
    {:ok, output} ->
      # Check for missing tool before storing
      case detect_missing_tool(output) do
        {:missing_tool, _, _} = missing_info ->
          # Store the missing tool info for the caller to handle
          Map.put(state.node_outputs, state.current_node, Map.put(output, :_missing_tool, missing_info))

        nil ->
          Map.put(state.node_outputs, state.current_node, output)
      end

    {:error, _} ->
      state.node_outputs
  end
end
```

**Step 4: Update agent success handler to check for missing tool**

Modify the `handle_info` clause for successful agent completion:

```elixir
@impl true
def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}}, state)
    when agent_id == state.current_agent_id do
  # Agent completed successfully - capture output
  node_outputs = capture_node_output(state)
  state = %{state | node_outputs: node_outputs}

  # Check if the node reported a missing tool
  case get_in(node_outputs, [state.current_node, :_missing_tool]) do
    {:missing_tool, tool, context} = missing_info ->
      Logger.warning("Node #{state.current_node} missing tool: #{tool}")
      handle_missing_tool(state, missing_info)
      # Broadcast need for rebuild
      broadcast_state_change(state, {:missing_tool, tool, context})
      PipelineRuns.update(state.project_path, state.run_id, %{status: :needs_rebuild})
      {:noreply, %{state | status: :needs_rebuild}}

    nil ->
      # Normal flow - continue with fan-out/checkpoint/advance logic
      node = find_node(state.dag, state.current_node)
      edge = find_edge_from(state.dag, state.current_node)

      cond do
        edge && edge.fan_out ->
          handle_fan_out(state)

        requires_checkpoint?(state, node) ->
          PipelineRuns.update(state.project_path, state.run_id, %{status: :paused})
          broadcast_state_change(state, :awaiting_approval)
          {:noreply, %{state | status: :paused}}

        true ->
          send(self(), :advance_to_next_node)
          {:noreply, state}
      end
  end
end
```

**Step 5: Run full test suite**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`

Expected: PASS

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline): wire missing_tool detection into agent completion flow"
```

---

## Task 8: Final Integration - Run All Tests

**Step 1: Run the complete test suite**

```bash
mix test
```

Expected: All tests pass

**Step 2: Manual verification (optional)**

1. Seed a new project and verify `requirements.txt` is created
2. Add a hook that needs python, verify the image builder sees it
3. (If possible) Run a worker that reports missing tool, verify requirements.txt is updated

**Step 3: Final commit with summary**

```bash
git add -A
git commit -m "feat: image builder improvements - auto-discover dependencies

- Seeder creates requirements.txt template on new projects
- Image builder gathers rich context (CLAUDE.md, AGENTS.md, hooks config, hook scripts)
- Workers report missing tools via fail-fast protocol
- Pipeline detects missing_tool errors and updates requirements.txt
- Designed for iterative discovery: fail → report → rebuild → retry"
```

---

## Summary

This plan implements the image builder improvements in 8 tasks:

1. **Seed requirements.txt** - Create template file for new projects
2. **Context gathering** - Read all relevant project files
3. **Rich prompt** - Build comprehensive prompt with all context
4. **Fail-fast workers** - Add missing_tool protocol to worker prompts
5. **Detection function** - Parse missing_tool errors from output
6. **Update requirements** - Handle missing tool by updating requirements.txt
7. **Wire into flow** - Integrate detection into agent completion
8. **Final verification** - Run all tests

Each task follows TDD with failing test → implementation → passing test → commit.
