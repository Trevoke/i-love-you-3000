defmodule Orchestrator.AgentConfigTest do
  use ExUnit.Case, async: true

  alias Orchestrator.AgentConfig

  @test_dir System.tmp_dir!() |> Path.join("agent_config_test_#{:rand.uniform(10000)}")

  setup do
    File.mkdir_p!(Path.join(@test_dir, "agents"))
    on_exit(fn -> File.rm_rf!(@test_dir) end)
    %{base_dir: @test_dir}
  end

  describe "load/2" do
    test "loads agent config from JSON file", %{base_dir: base_dir} do
      config_path = Path.join([base_dir, "agents", "test-lead.json"])
      File.write!(config_path, ~s|{
        "name": "test-lead",
        "type": "lead",
        "system_prompt": "You are a test agent",
        "skills": ["brainstorming", "writing-plans"]
      }|)

      assert {:ok, config} = AgentConfig.load("test-lead", base_dir)
      assert config.name == "test-lead"
      assert config.type == :lead
      assert config.system_prompt == "You are a test agent"
      assert config.skills == ["brainstorming", "writing-plans"]
    end

    test "returns error for missing config", %{base_dir: base_dir} do
      assert {:error, :not_found} = AgentConfig.load("nonexistent", base_dir)
    end
  end

  describe "save/2" do
    test "saves agent config to JSON file", %{base_dir: base_dir} do
      config = %AgentConfig{
        name: "new-agent",
        type: :worker,
        system_prompt: "Do work",
        skills: ["testing"]
      }

      assert :ok = AgentConfig.save(config, base_dir)

      # Verify file was written
      path = Path.join([base_dir, "agents", "new-agent.json"])
      assert File.exists?(path)

      {:ok, content} = File.read(path)
      data = Jason.decode!(content)
      assert data["name"] == "new-agent"
      assert data["type"] == "worker"
    end
  end

  describe "delete/2" do
    test "deletes agent config file", %{base_dir: base_dir} do
      # Create a config first
      config_path = Path.join([base_dir, "agents", "to-delete.json"])
      File.write!(config_path, ~s|{"name": "to-delete", "type": "lead"}|)

      assert :ok = AgentConfig.delete("to-delete", base_dir)
      refute File.exists?(config_path)
    end

    test "returns error for missing config", %{base_dir: base_dir} do
      assert {:error, :not_found} = AgentConfig.delete("nonexistent", base_dir)
    end
  end

  describe "list/1" do
    test "returns all agent configs", %{base_dir: base_dir} do
      # Create two configs
      File.write!(
        Path.join([base_dir, "agents", "alpha.json"]),
        ~s|{"name": "alpha", "type": "lead", "skills": []}|
      )
      File.write!(
        Path.join([base_dir, "agents", "beta.json"]),
        ~s|{"name": "beta", "type": "worker", "skills": []}|
      )

      configs = AgentConfig.list(base_dir)

      assert length(configs) == 2
      names = Enum.map(configs, & &1.name) |> Enum.sort()
      assert names == ["alpha", "beta"]
    end

    test "returns empty list when no configs exist", %{base_dir: base_dir} do
      # Ensure agents dir is empty
      agents_dir = Path.join(base_dir, "agents")
      File.ls!(agents_dir) |> Enum.each(&File.rm!(Path.join(agents_dir, &1)))

      assert AgentConfig.list(base_dir) == []
    end
  end
end
