defmodule Orchestrator.AgentConfigTest do
  use ExUnit.Case, async: true

  alias Orchestrator.AgentConfig

  setup do
    project_path = Orchestrator.TestHelpers.tmp_project!("agent_config_test")
    %{project_path: project_path}
  end

  describe "load/2" do
    test "loads agent config from JSON file", %{project_path: project_path} do
      config_path = Path.join([project_path, ".ilyk3k", "agents", "test-lead.json"])
      File.write!(config_path, ~s|{
        "name": "test-lead",
        "type": "lead",
        "system_prompt": "You are a test agent",
        "skills": ["brainstorming", "writing-plans"]
      }|)

      assert {:ok, config} = AgentConfig.load("test-lead", project_path)
      assert config.name == "test-lead"
      assert config.type == :lead
      assert config.system_prompt == "You are a test agent"
      assert config.skills == ["brainstorming", "writing-plans"]
    end

    test "returns error for missing config", %{project_path: project_path} do
      assert {:error, :not_found} = AgentConfig.load("nonexistent", project_path)
    end

    test "loads agent config with requires_approval field", %{project_path: project_path} do
      config_path =
        Path.join([project_path, ".ilyk3k", "agents", "checkpoint-agent.json"])

      File.write!(config_path, ~s|{
        "name": "checkpoint-agent",
        "type": "worker",
        "skills": [],
        "requires_approval": true
      }|)

      assert {:ok, config} = AgentConfig.load("checkpoint-agent", project_path)
      assert config.requires_approval == true
    end

    test "loads agent config with on_failure_prompt field", %{project_path: project_path} do
      config_path = Path.join([project_path, ".ilyk3k", "agents", "retry-agent.json"])
      File.write!(config_path, ~s|{
        "name": "retry-agent",
        "type": "worker",
        "skills": [],
        "on_failure_prompt": "Evaluate the error and decide: retry or pause"
      }|)

      assert {:ok, config} = AgentConfig.load("retry-agent", project_path)
      assert config.on_failure_prompt == "Evaluate the error and decide: retry or pause"
    end
  end

  describe "save/2" do
    test "saves agent config to JSON file", %{project_path: project_path} do
      config = %AgentConfig{
        name: "new-agent",
        type: :worker,
        system_prompt: "Do work",
        skills: ["testing"]
      }

      assert :ok = AgentConfig.save(config, project_path)

      # Verify file was written
      path = Path.join([project_path, ".ilyk3k", "agents", "new-agent.json"])
      assert File.exists?(path)

      {:ok, content} = File.read(path)
      data = Jason.decode!(content)
      assert data["name"] == "new-agent"
      assert data["type"] == "worker"
    end
  end

  describe "delete/2" do
    test "deletes agent config file", %{project_path: project_path} do
      # Create a config first
      config_path = Path.join([project_path, ".ilyk3k", "agents", "to-delete.json"])
      File.write!(config_path, ~s|{"name": "to-delete", "type": "lead"}|)

      assert :ok = AgentConfig.delete("to-delete", project_path)
      refute File.exists?(config_path)
    end

    test "returns error for missing config", %{project_path: project_path} do
      assert {:error, :not_found} = AgentConfig.delete("nonexistent", project_path)
    end
  end

  describe "list/1" do
    test "returns all agent configs", %{project_path: project_path} do
      # Create two configs
      agents_dir = Path.join([project_path, ".ilyk3k", "agents"])

      File.write!(
        Path.join(agents_dir, "alpha.json"),
        ~s|{"name": "alpha", "type": "lead", "skills": []}|
      )

      File.write!(
        Path.join(agents_dir, "beta.json"),
        ~s|{"name": "beta", "type": "worker", "skills": []}|
      )

      configs = AgentConfig.list(project_path)

      assert length(configs) == 2
      names = Enum.map(configs, & &1.name) |> Enum.sort()
      assert names == ["alpha", "beta"]
    end

    test "returns empty list when no configs exist", %{project_path: project_path} do
      # Ensure agents dir is empty
      agents_dir = Path.join([project_path, ".ilyk3k", "agents"])
      File.ls!(agents_dir) |> Enum.each(&File.rm!(Path.join(agents_dir, &1)))

      assert AgentConfig.list(project_path) == []
    end
  end
end
