defmodule Orchestrator.Integration.AgentConfigIntegrationTest do
  @moduledoc """
  Integration test for agent config full flow.
  Tests: load config -> resolve skills -> build command.

  Run with: mix test --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Orchestrator.AgentConfig
  alias Orchestrator.GlobalSkills
  alias Orchestrator.Sandbox.PortRunner

  @test_dir System.tmp_dir!() |> Path.join("integration_test_#{:rand.uniform(10000)}")

  setup do
    # Create test directory structure
    File.mkdir_p!(Path.join([@test_dir, ".ilyk3k", "agents"]))
    File.mkdir_p!(Path.join([@test_dir, "skills", "test-skill"]))
    File.write!(Path.join([@test_dir, "skills", "test-skill", "SKILL.md"]), "# Test Skill")

    # Create test agent config
    File.write!(
      Path.join([@test_dir, ".ilyk3k", "agents", "test-agent.json"]),
      Jason.encode!(%{
        "name" => "test-agent",
        "type" => "lead",
        "system_prompt" => "You are a test agent",
        "skills" => ["test-skill"]
      })
    )

    on_exit(fn -> File.rm_rf(@test_dir) end)
    %{base_dir: @test_dir}
  end

  test "full flow: load config, resolve skills, build command", %{base_dir: base_dir} do
    # Load config
    {:ok, config} = AgentConfig.load("test-agent", base_dir)
    assert config.name == "test-agent"
    assert config.skills == ["test-skill"]

    # Verify skill exists
    skills = GlobalSkills.list(base_dir)
    assert "test-skill" in skills

    # Build command with config data
    skill_path = GlobalSkills.skill_path("test-skill", base_dir)
    home = System.user_home!()

    opts = %{
      prompt: "Hello",
      codebase_path: "/tmp/project",
      image: nil,
      resume_session: nil,
      volumes: [{skill_path, Path.join([home, ".claude", "skills", "test-skill"])}],
      system_prompt: config.system_prompt,
      env: []
    }

    {cmd, args} = PortRunner.build_command(opts)

    assert cmd == "docker"
    assert "--append-system-prompt" in args
    assert "You are a test agent" in args
    assert "-v" in args
  end
end
