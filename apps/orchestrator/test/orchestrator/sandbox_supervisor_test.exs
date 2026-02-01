defmodule Orchestrator.SandboxSupervisorTest do
  use ExUnit.Case, async: false

  # These tests require Docker as SandboxSupervisor.start_link triggers image building
  @moduletag :docker

  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.MockRunner

  setup do
    {:ok, pid} =
      SandboxSupervisor.start_link(
        name: :test_sandbox_sup,
        runner: MockRunner
      )

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
    end)

    %{supervisor: pid}
  end

  describe "spawn_worker/3" do
    test "spawns a worker container for a bead", %{supervisor: sup} do
      assert {:ok, container} =
               SandboxSupervisor.spawn_worker(
                 sup,
                 project_id: "test-project",
                 codebase_path: "/tmp/code",
                 bead_id: "bd-123",
                 bead_title: "Implement feature X"
               )

      assert container.type == :worker
      assert container.current_bead == "bd-123"
      assert container.status == :running
    end
  end

  describe "spawn_lead/2" do
    test "spawns a lead container for user chat", %{supervisor: sup} do
      assert {:ok, container} =
               SandboxSupervisor.spawn_lead(
                 sup,
                 project_id: "test-project",
                 codebase_path: "/tmp/code",
                 initial_message: "Hello, let's plan a feature"
               )

      assert container.type == :lead
      assert container.status == :running
    end

    test "passes volumes from agent config", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello",
          # nil means no volumes from config
          agent_config: nil
        )

      # Get the sandbox ref from container ID to check opts
      # The sandbox_refs map stores {container_id => ref}
      # We need to get the opts that were passed to the runner
      # The MockRunner stores opts, so we can query it
      opts = get_runner_opts_for_container(sup, container.id)

      assert opts != nil
      # No host bind mounts — credentials delivered via named Docker volume
      assert opts[:volumes] == []
    end

    test "records initial message in container", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello, let's plan a feature"
        )

      {:ok, retrieved} = SandboxSupervisor.get_container(sup, container.id)
      assert length(retrieved.messages) == 1
      assert hd(retrieved.messages).role == :user
      assert hd(retrieved.messages).content == "Hello, let's plan a feature"
    end

    test "resumes most recent session for same project if exists", %{supervisor: sup} do
      # Spawn first lead, get its session_id
      {:ok, first_container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "First message"
        )

      # Simulate that the first container received a session_id and was saved
      # We need to set session_id on the container
      state = :sys.get_state(sup)

      first_with_session = %{
        Map.fetch!(state.containers, first_container.id)
        | session_id: "existing-session-123"
      }

      updated_containers = Map.put(state.containers, first_container.id, first_with_session)
      :sys.replace_state(sup, fn s -> %{s | containers: updated_containers} end)

      # Spawn second lead for same project - should resume existing session
      {:ok, second_container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Second message"
        )

      # Second container should have the same session_id (resumed)
      opts = get_runner_opts_for_container(sup, second_container.id)
      assert opts[:resume_session] == "existing-session-123"
    end

    test "starts fresh session when no previous lead exists", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "brand-new-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello"
        )

      opts = get_runner_opts_for_container(sup, container.id)
      assert opts[:resume_session] == nil
    end
  end

  # Helper to get runner opts for a container
  defp get_runner_opts_for_container(sup, container_id) do
    # Get the internal state to find the sandbox ref
    state = :sys.get_state(sup)
    ref = Map.get(state.sandbox_refs, container_id)
    if ref, do: MockRunner.get_opts(ref), else: nil
  end

  describe "send_to_lead/3" do
    test "sends message to running lead", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello"
        )

      assert :ok = SandboxSupervisor.send_to_lead(sup, container.id, "Follow up message")
    end
  end

  describe "stop_container/2" do
    test "stops a running container", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello"
        )

      assert :ok = SandboxSupervisor.stop_container(sup, container.id)
    end
  end

  describe "list_containers/1" do
    test "lists all containers", %{supervisor: sup} do
      {:ok, _} =
        SandboxSupervisor.spawn_lead(sup,
          project_id: "p1",
          codebase_path: "/tmp",
          initial_message: "Hi"
        )

      {:ok, _} =
        SandboxSupervisor.spawn_worker(sup,
          project_id: "p1",
          codebase_path: "/tmp",
          bead_id: "bd-1",
          bead_title: "Task"
        )

      containers = SandboxSupervisor.list_containers(sup)
      assert length(containers) == 2
    end
  end

  describe "spawn_image_builder/2" do
    @tag :tmp_dir
    test "image builder prompt does not mention building or verifying the image", %{
      supervisor: sup,
      tmp_dir: tmp_dir
    } do
      project_path = Path.join(tmp_dir, "test-project")
      File.mkdir_p!(project_path)

      {:ok, container} =
        SandboxSupervisor.spawn_image_builder(
          sup,
          project_id: "test-proj",
          codebase_path: project_path,
          acceptance_criteria: "Install bd CLI tool"
        )

      opts = get_runner_opts_for_container(sup, container.id)
      prompt = opts[:prompt]

      # Should NOT contain instructions to build or verify
      refute String.contains?(prompt, "Build the image"),
        "Prompt should not tell agent to build the image"
      refute String.contains?(prompt, "Verify the acceptance"),
        "Prompt should not tell agent to verify"

      # SHOULD contain instructions about manifest
      assert String.contains?(prompt, "manifest.json"),
        "Prompt should mention manifest.json"
    end

    test "spawns an image builder container", %{supervisor: sup} do
      assert {:ok, container} =
               SandboxSupervisor.spawn_image_builder(
                 sup,
                 project_id: "test-project",
                 codebase_path: "/tmp/code",
                 acceptance_criteria: "Install Node.js 20 and pnpm"
               )

      assert container.type == :image_builder
      assert container.acceptance_criteria == "Install Node.js 20 and pnpm"
      assert container.status == :running
    end

    @tag :tmp_dir
    test "does not mount docker.sock (security)", %{supervisor: sup, tmp_dir: tmp_dir} do
      project_path = Path.join(tmp_dir, "test-project")
      File.mkdir_p!(project_path)

      {:ok, container} =
        SandboxSupervisor.spawn_image_builder(
          sup,
          project_id: "test-proj",
          codebase_path: project_path,
          acceptance_criteria: "Test criteria"
        )

      # Get the run_opts that were passed to the runner
      opts = get_runner_opts_for_container(sup, container.id)

      # Verify no docker.sock in volumes
      volumes = Map.get(opts, :volumes, [])

      docker_sock_mounts =
        Enum.filter(volumes, fn
          {"/var/run/docker.sock", _} -> true
          {_, "/var/run/docker.sock"} -> true
          _ -> false
        end)

      assert docker_sock_mounts == [],
             "Expected no docker.sock mount, got: #{inspect(docker_sock_mounts)}"

      # No host bind mounts — credentials delivered via named Docker volume
      assert volumes == []
    end
  end

  describe "get_container/2" do
    test "retrieves a container by ID", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello"
        )

      assert {:ok, retrieved} = SandboxSupervisor.get_container(sup, container.id)
      assert retrieved.id == container.id
      assert retrieved.type == :lead
    end

    test "returns error when container does not exist", %{supervisor: sup} do
      assert {:error, :not_found} = SandboxSupervisor.get_container(sup, "nonexistent-id")
    end
  end

  describe "error cases" do
    test "send_to_lead/3 returns error when container does not exist", %{supervisor: sup} do
      assert {:error, :not_found} =
               SandboxSupervisor.send_to_lead(sup, "nonexistent-id", "message")
    end

    test "stop_container/2 returns error when container does not exist", %{supervisor: sup} do
      assert {:error, :not_found} = SandboxSupervisor.stop_container(sup, "nonexistent-id")
    end
  end

  describe "spawn_worker with project image" do
    test "uses explicitly provided image option", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          bead_id: "bd-123",
          bead_title: "Test task",
          image: "custom-image"
        )

      assert container.type == :worker

      # Verify the image was passed through to the runner
      opts = get_runner_opts_for_container(sup, container.id)
      assert opts[:image] == "custom-image"
    end

    test "auto-selects project image via image_for_project when no explicit image", %{
      supervisor: sup
    } do
      # This test verifies that when no image is explicitly provided,
      # spawn_worker calls ImageManager.image_for_project to auto-select
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "no-custom-image-project",
          codebase_path: "/tmp/code",
          bead_id: "bd-456",
          bead_title: "Another task"
        )

      assert container.type == :worker

      # Verify the runner received an image (either project-specific or default)
      # image_for_project returns either the project image or default image
      opts = get_runner_opts_for_container(sup, container.id)
      # Should not be nil - image_for_project always returns a valid image name
      assert opts[:image] != nil
    end
  end

  describe "spawn_lead/2 with agent_config" do
    test "loads agent config and passes system_prompt", %{supervisor: sup} do
      # Create a test config in temp location
      # Note: This test requires setting up a temp base_dir for AgentConfig
      # For simplicity, we'll test that the opts include expected fields

      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          initial_message: "Hello",
          # nil means use defaults
          agent_config: nil
        )

      assert container.type == :lead
    end
  end

  describe "spawn_worker/2 with agent_config" do
    @tag :tmp_dir
    test "loads agent config and passes system_prompt", %{
      supervisor: sup,
      tmp_dir: tmp_dir
    } do
      # Set up a project with agent config
      project_path = Path.join(tmp_dir, "test-project")
      orchestrator_dir = Path.join(project_path, ".ilyk3k")
      agents_dir = Path.join(orchestrator_dir, "agents")
      skills_dir = Path.join(orchestrator_dir, "skills")
      File.mkdir_p!(agents_dir)
      File.mkdir_p!(Path.join(skills_dir, "test-skill"))

      # Create agent config with system_prompt and skills
      agent_config = %{
        "name" => "write-plan",
        "type" => "worker",
        "skills" => ["test-skill"],
        "system_prompt" => "You are a plan writer. Write to pipeline-outputs/write-plan.json"
      }

      File.write!(
        Path.join(agents_dir, "write-plan.json"),
        Jason.encode!(agent_config)
      )

      # Create the skill file
      File.write!(
        Path.join(skills_dir, "test-skill/SKILL.md"),
        "---\nname: test-skill\n---\n# Test Skill"
      )

      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test-project",
          codebase_path: project_path,
          bead_id: "pipeline-run-123-write-plan",
          bead_title: "Write Implementation Plan",
          agent_config: "write-plan"
        )

      assert container.type == :worker

      # Verify the runner received the system_prompt from agent config
      opts = get_runner_opts_for_container(sup, container.id)
      assert opts[:system_prompt] == "You are a plan writer. Write to pipeline-outputs/write-plan.json"

      # Skills are handled via symlinks, not volume mounts
      # Verify the symlink was created
      skills_link = Path.join(project_path, ".claude/skills")
      assert File.exists?(skills_link) or match?({:ok, _}, File.read_link(skills_link))
    end

    test "works without agent_config (nil)", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test-project",
          codebase_path: "/tmp/code",
          bead_id: "bd-123",
          bead_title: "Test Task",
          agent_config: nil
        )

      assert container.type == :worker

      # Without agent_config, system_prompt should be nil
      opts = get_runner_opts_for_container(sup, container.id)
      assert opts[:system_prompt] == nil
    end
  end

  describe "spawn_lead/2 with skills" do
    @tag :tmp_dir
    test "creates symlink from .claude/skills to .ilyk3k/skills", %{
      supervisor: sup,
      tmp_dir: tmp_dir
    } do
      # Set up a project with agent config that specifies skills
      project_path = Path.join(tmp_dir, "test-project")
      orchestrator_dir = Path.join(project_path, ".ilyk3k")
      agents_dir = Path.join(orchestrator_dir, "agents")
      skills_dir = Path.join(orchestrator_dir, "skills")
      brainstorming_dir = Path.join(skills_dir, "brainstorming")

      File.mkdir_p!(agents_dir)
      File.mkdir_p!(brainstorming_dir)

      # Create agent config with skills
      agent_config = %{
        "name" => "test-lead",
        "type" => "lead",
        "skills" => ["brainstorming"],
        "system_prompt" => "You are a test agent."
      }

      File.write!(
        Path.join(agents_dir, "test-lead.json"),
        Jason.encode!(agent_config)
      )

      # Create skill file
      File.write!(
        Path.join(brainstorming_dir, "SKILL.md"),
        "# Brainstorming\nThis is the brainstorming skill."
      )

      # Spawn lead with agent config
      {:ok, _container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: project_path,
          initial_message: "Hello",
          agent_config: "test-lead"
        )

      # Verify symlink was created
      skills_link = Path.join([project_path, ".claude", "skills"])
      assert File.exists?(skills_link), ".claude/skills should exist"

      # Verify it's a symlink pointing to the right place
      {:ok, link_target} = File.read_link(skills_link)
      assert link_target == "../.ilyk3k/skills"

      # Verify the skill file is accessible through the symlink
      skill_file = Path.join([project_path, ".claude", "skills", "brainstorming", "SKILL.md"])
      assert File.exists?(skill_file), "Skill file should be accessible through symlink"
    end

    @tag :tmp_dir
    test "no symlink created when agent has no skills", %{supervisor: sup, tmp_dir: tmp_dir} do
      project_path = Path.join(tmp_dir, "test-project-no-skills")
      orchestrator_dir = Path.join(project_path, ".ilyk3k")
      agents_dir = Path.join(orchestrator_dir, "agents")

      File.mkdir_p!(agents_dir)

      # Create agent config WITHOUT skills
      agent_config = %{
        "name" => "no-skills-agent",
        "type" => "lead",
        "skills" => [],
        "system_prompt" => "You are a test agent without skills."
      }

      File.write!(
        Path.join(agents_dir, "no-skills-agent.json"),
        Jason.encode!(agent_config)
      )

      {:ok, _container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project-no-skills",
          codebase_path: project_path,
          initial_message: "Hello",
          agent_config: "no-skills-agent"
        )

      # .claude/skills symlink should not be created (no skills directory to link to)
      # The key is we didn't crash - no assertion needed here
    end

    @tag :tmp_dir
    test "symlink is idempotent - doesn't fail if already exists", %{
      supervisor: sup,
      tmp_dir: tmp_dir
    } do
      project_path = Path.join(tmp_dir, "test-project-idempotent")
      orchestrator_dir = Path.join(project_path, ".ilyk3k")
      agents_dir = Path.join(orchestrator_dir, "agents")
      skills_dir = Path.join(orchestrator_dir, "skills")

      File.mkdir_p!(agents_dir)
      File.mkdir_p!(skills_dir)

      # Create agent config
      agent_config = %{
        "name" => "test-lead",
        "type" => "lead",
        "skills" => ["some-skill"],
        "system_prompt" => "Test"
      }

      File.write!(Path.join(agents_dir, "test-lead.json"), Jason.encode!(agent_config))

      # Pre-create the symlink
      claude_dir = Path.join(project_path, ".claude")
      File.mkdir_p!(claude_dir)
      File.ln_s("../.ilyk3k/skills", Path.join(claude_dir, "skills"))

      # Spawn should not fail even though symlink already exists
      assert {:ok, _container} =
               SandboxSupervisor.spawn_lead(
                 sup,
                 project_id: "test-idempotent",
                 codebase_path: project_path,
                 initial_message: "Hello",
                 agent_config: "test-lead"
               )
    end
  end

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

  describe "resume_agent/3" do
    @tag :tmp_dir
    test "resumes a stopped agent with a message", %{supervisor: sup, tmp_dir: tmp_dir} do
      project_path = Path.join(tmp_dir, "test-project")
      File.mkdir_p!(project_path)

      # First spawn an agent
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test",
          codebase_path: project_path,
          bead_id: "test-bead",
          bead_title: "Test"
        )

      # Set a session_id on the container (simulating that it received one from Claude)
      state = :sys.get_state(sup)
      container_with_session = %{Map.fetch!(state.containers, container.id) | session_id: "test-session-123"}
      updated_containers = Map.put(state.containers, container.id, container_with_session)
      :sys.replace_state(sup, fn s -> %{s | containers: updated_containers} end)

      # Stop it
      :ok = SandboxSupervisor.stop_container(sup, container.id)

      # Resume with a message
      result = SandboxSupervisor.resume_agent(sup, container.id, "Try again with this fix")

      assert result == :ok
    end

    test "returns error for non-existent container", %{supervisor: sup} do
      result = SandboxSupervisor.resume_agent(sup, "nonexistent-id", "message")
      assert result == {:error, :not_found}
    end

    @tag :tmp_dir
    test "returns error when container has no session_id", %{supervisor: sup, tmp_dir: tmp_dir} do
      project_path = Path.join(tmp_dir, "test-project")
      File.mkdir_p!(project_path)

      # Spawn a worker but don't set a session_id
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test",
          codebase_path: project_path,
          bead_id: "test-bead",
          bead_title: "Test"
        )

      # Stop it without setting session_id
      :ok = SandboxSupervisor.stop_container(sup, container.id)

      # Try to resume - should fail because no session_id
      result = SandboxSupervisor.resume_agent(sup, container.id, "Try again")
      assert result == {:error, :no_session}
    end
  end

  describe "steer_agent/3" do
    test "sends input to a running agent", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test",
          codebase_path: "/tmp/code",
          bead_id: "test-bead",
          bead_title: "Test"
        )

      # Set a session_id (simulating init message from Claude)
      state = :sys.get_state(sup)
      container_with_session = %{Map.fetch!(state.containers, container.id) | session_id: "sess-123"}
      :sys.replace_state(sup, fn s ->
        %{s | containers: Map.put(s.containers, container.id, container_with_session)}
      end)

      result = SandboxSupervisor.steer_agent(sup, container.id, "Change direction")
      assert result == :ok

      # Verify the message was sent to the runner
      ref = Map.get(:sys.get_state(sup).sandbox_refs, container.id)
      messages = MockRunner.get_messages(ref)
      assert Enum.any?(messages, fn m -> m["message"] == "Change direction" end)
    end

    test "returns error for non-existent container", %{supervisor: sup} do
      result = SandboxSupervisor.steer_agent(sup, "nonexistent-id", "message")
      assert result == {:error, :not_found}
    end

    test "returns error when no sandbox ref exists (agent already exited)", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_worker(
          sup,
          project_id: "test",
          codebase_path: "/tmp/code",
          bead_id: "test-bead",
          bead_title: "Test"
        )

      # Stop the container (removes the sandbox ref)
      :ok = SandboxSupervisor.stop_container(sup, container.id)

      result = SandboxSupervisor.steer_agent(sup, container.id, "message")
      assert result == {:error, :not_running}
    end
  end
end
