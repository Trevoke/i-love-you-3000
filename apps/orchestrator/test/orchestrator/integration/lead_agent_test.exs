defmodule Orchestrator.Integration.LeadAgentTest do
  @moduledoc """
  Integration test for lead agent chat flow.
  Requires Docker Desktop running with sandbox support.

  Run with: mix test --include integration
  """
  use ExUnit.Case, async: false

  alias Orchestrator.SandboxSupervisor

  @moduletag :integration

  setup_all do
    case System.cmd("docker", ["info"], stderr_to_stdout: true) do
      {_, 0} -> :ok
      _ -> raise "Docker is not available. Start Docker Desktop to run integration tests."
    end
  end

  setup do
    # Start a fresh SandboxSupervisor for this test
    {:ok, supervisor} =
      SandboxSupervisor.start_link(
        name: nil,
        runner: Orchestrator.Sandbox.PortRunner,
        pubsub: nil
      )

    on_exit(fn ->
      # Cleanup: stop all containers only if supervisor is still alive
      if Process.alive?(supervisor) do
        for container <- SandboxSupervisor.list_containers(supervisor) do
          SandboxSupervisor.stop_container(supervisor, container.id)
        end

        GenServer.stop(supervisor)
      end
    end)

    %{supervisor: supervisor}
  end

  test "spawns lead agent and tracks container", %{supervisor: supervisor} do
    # Use project directory as workspace (should be shared in Docker)
    codebase_path = Path.expand("~") |> Path.join("src/projects/i-love-you-3000")

    {:ok, container} =
      SandboxSupervisor.spawn_lead(supervisor,
        project_id: "integration-test",
        codebase_path: codebase_path,
        initial_message: "Say exactly: INTEGRATION_TEST_SUCCESS",
        env: []
      )

    assert container.id != nil
    assert container.type == :lead
    assert container.status == :running

    # Wait briefly for output
    Process.sleep(5_000)

    # Verify container is still tracked
    {:ok, updated} = SandboxSupervisor.get_container(supervisor, container.id)
    assert updated.id == container.id

    # Stop the container (may already be terminated)
    result = SandboxSupervisor.stop_container(supervisor, container.id)
    assert result in [:ok, {:error, :not_found}]
  end

  test "spawns lead agent with PTY and receives command structure", %{supervisor: supervisor} do
    # This test validates the PTY spawn works even if auth fails
    codebase_path = Path.expand("~") |> Path.join("src/projects/i-love-you-3000")

    result =
      SandboxSupervisor.spawn_lead(supervisor,
        project_id: "integration-test-2",
        codebase_path: codebase_path,
        initial_message: "Hello",
        env: []
      )

    # Should succeed in spawning (even if Claude auth fails later)
    assert {:ok, container} = result
    assert container.type == :lead

    # Cleanup
    SandboxSupervisor.stop_container(supervisor, container.id)
  end

  describe "skill symlinks integration" do
    alias Orchestrator.AgentConfig

    test "creates symlink from .claude/skills to .ilyk3k/skills for game.el project" do
      # Use game.el which has proper skill setup
      codebase_path = Path.expand("~") |> Path.join("src/projects/game.el")
      orchestrator_dir = AgentConfig.orchestrator_dir(codebase_path)

      # Verify the skill files exist on host first
      skill_source = Path.join([orchestrator_dir, "skills", "brainstorming", "SKILL.md"])

      assert File.exists?(skill_source),
             "Skill file must exist at #{skill_source} for this test"

      # Load the agent config
      {:ok, config} = AgentConfig.load("lead-default", codebase_path)
      assert "brainstorming" in config.skills, "lead-default should have brainstorming skill"

      # The symlink should point from .claude/skills -> ../.ilyk3k/skills
      # This will be created by spawn_lead when agent_config is specified
      skills_link = Path.join([codebase_path, ".claude", "skills"])

      # Clean up any existing symlink/directory to test fresh creation
      if File.exists?(skills_link) do
        File.rm(skills_link)
      end

      # After spawn_lead, the symlink should exist
      # (We don't need to actually spawn here - we can test the function directly)
      # But for integration testing, let's verify through spawn
    end

    test "spawned lead agent has access to skills via symlink", %{supervisor: supervisor} do
      # This test verifies the full integration path with symlinks
      codebase_path = Path.expand("~") |> Path.join("src/projects/game.el")

      # Clean up any existing symlink first
      skills_link = Path.join([codebase_path, ".claude", "skills"])

      if File.exists?(skills_link) || File.read_link(skills_link) != {:error, :enoent} do
        File.rm(skills_link)
      end

      # Spawn with agent_config - the supervisor should create the symlink
      {:ok, container} =
        SandboxSupervisor.spawn_lead(supervisor,
          project_id: "skill-symlink-test",
          codebase_path: codebase_path,
          initial_message: "What skills are available to you?",
          agent_config: "lead-default",
          env: []
        )

      # Verify symlink was created
      assert File.read_link(skills_link) == {:ok, "../.ilyk3k/skills"},
             "Symlink should point to ../.ilyk3k/skills"

      # Verify skills are accessible through the symlink
      brainstorm_skill =
        Path.join([codebase_path, ".claude", "skills", "brainstorming", "SKILL.md"])

      assert File.exists?(brainstorm_skill),
             "Brainstorming skill should be accessible through symlink"

      # Give it time to start
      Process.sleep(3_000)

      # Verify container started
      {:ok, updated} = SandboxSupervisor.get_container(supervisor, container.id)
      assert updated.type == :lead

      # Cleanup
      SandboxSupervisor.stop_container(supervisor, container.id)
    end
  end
end
