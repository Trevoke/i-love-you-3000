defmodule Orchestrator.ProjectImageBuilderTest do
  use ExUnit.Case, async: false

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.SandboxSupervisor

  setup do
    test_dir =
      Path.join(System.tmp_dir!(), "proj_builder_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, project_name: "test-proj-#{System.unique_integer([:positive])}"}
  end

  describe "build_with_retry/4" do
    test "module and function exist" do
      # Verify the module exists and exports build_with_retry/4
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 4)
    end
  end

  describe "build_with_retry/4 integration" do
    test "build_with_retry is callable with 3 and 4 arity" do
      # Verify the required functions exist for the build loop
      # verify_image and format_verification_failures are private (used internally)
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 3)
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 4)
    end
  end

  describe "spawn_and_wait_for_agent/3" do
    # These tests require Docker as SandboxSupervisor.start_link triggers image building
    @describetag :docker

    setup %{project_path: project_path} do
      # Start a supervisor with MockRunner for testing
      {:ok, sup} =
        SandboxSupervisor.start_link(
          name: nil,
          runner: Orchestrator.Sandbox.MockRunner
        )

      on_exit(fn -> if Process.alive?(sup), do: GenServer.stop(sup) end)
      %{supervisor: sup, project_path: project_path}
    end

    test "spawns image builder agent and returns :ok on success", %{
      supervisor: sup,
      project_path: project_path
    } do
      # Spawn a task to run spawn_and_wait_for_agent which will poll for completion
      task =
        Task.async(fn ->
          ProjectImageBuilder.spawn_and_wait_for_agent(
            sup,
            project_path,
            "Write a test Dockerfile"
          )
        end)

      # Give it time to spawn the container
      Process.sleep(100)

      # Verify container was created
      containers = SandboxSupervisor.list_containers(sup)
      assert length(containers) == 1
      [container] = containers
      assert container.type == :image_builder
      assert container.acceptance_criteria == "Write a test Dockerfile"

      # Simulate successful termination by updating the container state
      # This mimics what handle_info(:pty_exit, ...) does
      state = :sys.get_state(sup)
      terminated_container = %{container | status: :terminated, terminated_reason: {:exit, 0}}
      new_containers = Map.put(state.containers, container.id, terminated_container)
      :sys.replace_state(sup, fn s -> %{s | containers: new_containers} end)

      # Wait for the task to complete
      result = Task.await(task, 5000)
      assert result == :ok
    end

    test "returns error when agent fails", %{supervisor: sup, project_path: project_path} do
      task =
        Task.async(fn ->
          ProjectImageBuilder.spawn_and_wait_for_agent(
            sup,
            project_path,
            "Write a test Dockerfile"
          )
        end)

      # Give it time to spawn the container
      Process.sleep(100)

      # Simulate failed termination
      [container] = SandboxSupervisor.list_containers(sup)
      state = :sys.get_state(sup)
      terminated_container = %{container | status: :terminated, terminated_reason: {:exit, 1}}
      new_containers = Map.put(state.containers, container.id, terminated_container)
      :sys.replace_state(sup, fn s -> %{s | containers: new_containers} end)

      result = Task.await(task, 5000)
      assert result == {:error, {:agent_failed, {:exit, 1}}}
    end

    test "returns error on timeout", %{supervisor: sup, project_path: project_path} do
      # Use a very short timeout to test timeout behavior
      result =
        ProjectImageBuilder.spawn_and_wait_for_agent(
          sup,
          project_path,
          "Write a test Dockerfile",
          timeout: 50
        )

      # Container stays in :running state, so it should timeout
      assert result == {:error, :timeout}
    end
  end

  describe "build_prompt/3" do
    test "includes requirements.txt content", %{project_path: project_path} do
      context = %{
        requirements: "emacs\npython3\n",
        claude_md: "",
        agents_md: "",
        hooks_config: %{},
        hook_scripts: %{},
        agent_configs: %{},
        package_manifests: %{}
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
        hook_scripts: %{},
        agent_configs: %{},
        package_manifests: %{}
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
        hook_scripts: %{"validate.py" => "import subprocess\nsubprocess.run(['emacs'])"},
        agent_configs: %{},
        package_manifests: %{}
      }

      prompt = ProjectImageBuilder.build_prompt(project_path, context, nil)

      assert String.contains?(prompt, "## Claude Hooks Config")
      assert String.contains?(prompt, "python3 validate.py")
      assert String.contains?(prompt, "## Hook Scripts")
      assert String.contains?(prompt, "import subprocess")
    end

    test "includes previous feedback when present", %{project_path: project_path} do
      context = %{
        requirements: "",
        claude_md: "",
        agents_md: "",
        hooks_config: %{},
        hook_scripts: %{},
        agent_configs: %{},
        package_manifests: %{}
      }

      feedback = "E: Package 'emacs' has no installation candidate"

      prompt = ProjectImageBuilder.build_prompt(project_path, context, feedback)

      assert String.contains?(prompt, "## Previous Feedback")
      assert String.contains?(prompt, "E: Package 'emacs' has no installation candidate")
    end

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
  end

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
  end

  describe "verify_tool/2" do
    @tag :docker
    test "returns :ok when verify command succeeds" do
      # Use alpine image which is small; use 'true' which always exits 0
      tool = %{"name" => "true", "verify" => "true"}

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
          %{"name" => "sh", "verify" => "true"},
          %{"name" => "cat", "verify" => "cat --help"}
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
          %{"name" => "true", "verify" => "true"},
          %{"name" => "nonexistent1", "verify" => "nonexistent1 --version"},
          %{"name" => "nonexistent2", "verify" => "nonexistent2 --version"}
        ]
      }

      manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])
      File.write!(manifest_path, Jason.encode!(manifest))

      assert {:error, {:verification_failed, failures}} =
               ProjectImageBuilder.verify_image("alpine:latest", project_path)

      # Should have exactly 2 failures (true succeeds)
      assert length(failures) == 2

      # Extract names from failures
      failed_names = Enum.map(failures, fn {:error, {name, _, _}} -> name end)
      assert "nonexistent1" in failed_names
      assert "nonexistent2" in failed_names
    end
  end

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
end
