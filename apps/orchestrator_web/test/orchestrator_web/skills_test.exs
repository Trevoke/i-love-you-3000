defmodule OrchestratorWeb.SkillsTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.Skills

  @test_project_dir System.tmp_dir!()
                    |> Path.join("orchestrator_skills_test_#{:rand.uniform(100_000)}")
  @skills_dir Path.join(@test_project_dir, ".i-love-you-3000/skills")

  setup do
    File.mkdir_p!(@skills_dir)
    on_exit(fn -> File.rm_rf!(@test_project_dir) end)
    :ok
  end

  describe "load/2" do
    test "loads skill from directory with SKILL.md" do
      content = """
      ---
      name: Test Skill
      description: A test skill for testing
      ---

      # Test Skill

      This is the content.
      """

      skill_dir = Path.join(@skills_dir, "test-skill")
      File.mkdir_p!(skill_dir)
      File.write!(Path.join(skill_dir, "SKILL.md"), content)

      skill = Skills.load(@test_project_dir, "test-skill")
      assert skill.name == "Test Skill"
      assert skill.description == "A test skill for testing"
      assert skill.content =~ "This is the content"
    end

    test "returns nil for missing skill" do
      assert Skills.load(@test_project_dir, "missing") == nil
    end
  end

  describe "save/3" do
    test "writes skill to directory with SKILL.md" do
      skill = %Skills.Skill{
        filename: "new-skill",
        name: "New Skill",
        description: "Brand new",
        content: "# New Skill\n\nContent here."
      }

      :ok = Skills.save(@test_project_dir, "new-skill", skill)

      # Verify directory and SKILL.md were created
      skill_dir = Path.join(@skills_dir, "new-skill")
      assert File.dir?(skill_dir)
      assert File.exists?(Path.join(skill_dir, "SKILL.md"))

      loaded = Skills.load(@test_project_dir, "new-skill")
      assert loaded.name == "New Skill"
      assert loaded.content =~ "Content here"
    end
  end

  describe "list/1" do
    test "lists all skills in directory" do
      # Create skill directories with SKILL.md
      for {name, desc} <- [{"a", "First"}, {"b", "Second"}] do
        skill_dir = Path.join(@skills_dir, name)
        File.mkdir_p!(skill_dir)

        File.write!(
          Path.join(skill_dir, "SKILL.md"),
          "---\nname: #{name}\ndescription: #{desc}\n---\n# #{name}"
        )
      end

      skills = Skills.list(@test_project_dir)
      assert length(skills) == 2
      filenames = Enum.map(skills, & &1.filename) |> Enum.sort()
      assert filenames == ["a", "b"]
    end

    test "ignores directories without SKILL.md" do
      # Create one valid skill directory
      valid_dir = Path.join(@skills_dir, "valid")
      File.mkdir_p!(valid_dir)

      File.write!(
        Path.join(valid_dir, "SKILL.md"),
        "---\nname: valid\ndescription: Valid\n---\n# Valid"
      )

      # Create invalid directory (no SKILL.md)
      invalid_dir = Path.join(@skills_dir, "invalid")
      File.mkdir_p!(invalid_dir)
      File.write!(Path.join(invalid_dir, "README.md"), "Not a skill")

      skills = Skills.list(@test_project_dir)
      assert length(skills) == 1
      assert hd(skills).filename == "valid"
    end
  end

  describe "delete/2" do
    test "removes skill directory" do
      skill_dir = Path.join(@skills_dir, "to-delete")
      File.mkdir_p!(skill_dir)
      File.write!(Path.join(skill_dir, "SKILL.md"), "---\nname: delete-me\n---\n# Delete")

      assert File.dir?(skill_dir)
      Skills.delete(@test_project_dir, "to-delete")
      refute File.exists?(skill_dir)
    end
  end
end
