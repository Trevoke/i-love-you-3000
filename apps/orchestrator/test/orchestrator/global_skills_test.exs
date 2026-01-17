# apps/orchestrator/test/orchestrator/global_skills_test.exs
defmodule Orchestrator.GlobalSkillsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.GlobalSkills

  @test_dir System.tmp_dir!() |> Path.join("global_skills_test_#{:rand.uniform(10000)}")

  setup do
    skills_dir = Path.join(@test_dir, "skills")
    File.mkdir_p!(skills_dir)

    # Create mock skill directories
    File.mkdir_p!(Path.join(skills_dir, "brainstorming"))
    File.write!(Path.join([skills_dir, "brainstorming", "SKILL.md"]), "# Brainstorming")

    File.mkdir_p!(Path.join(skills_dir, "writing-plans"))
    File.write!(Path.join([skills_dir, "writing-plans", "SKILL.md"]), "# Writing Plans")

    on_exit(fn -> File.rm_rf!(@test_dir) end)
    %{base_dir: @test_dir}
  end

  describe "list/1" do
    test "returns skill directory names", %{base_dir: base_dir} do
      skills = GlobalSkills.list(base_dir)

      assert length(skills) == 2
      assert "brainstorming" in skills
      assert "writing-plans" in skills
    end

    test "returns empty list when no skills exist", %{base_dir: base_dir} do
      empty_dir = Path.join(base_dir, "empty")
      File.mkdir_p!(Path.join(empty_dir, "skills"))

      assert GlobalSkills.list(empty_dir) == []
    end
  end

  describe "skill_path/2" do
    test "returns full path to skill directory", %{base_dir: base_dir} do
      path = GlobalSkills.skill_path("brainstorming", base_dir)
      assert path == Path.join([base_dir, "skills", "brainstorming"])
    end
  end
end
