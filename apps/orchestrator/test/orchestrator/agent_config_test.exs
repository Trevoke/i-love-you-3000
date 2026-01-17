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
end
