defmodule OrchestratorWeb.SkillsTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.Skills

  @test_project_dir System.tmp_dir!() |> Path.join("orchestrator_skills_test_#{:rand.uniform(100000)}")
  @skills_dir Path.join(@test_project_dir, ".i-love-you-3000/skills")

  setup do
    File.mkdir_p!(@skills_dir)
    on_exit(fn -> File.rm_rf!(@test_project_dir) end)
    :ok
  end

  describe "load/2" do
    test "loads skill from markdown file" do
      content = """
      ---
      name: Test Skill
      description: A test skill for testing
      ---

      # Test Skill

      This is the content.
      """
      File.write!(Path.join(@skills_dir, "test.md"), content)

      skill = Skills.load(@test_project_dir, "test.md")
      assert skill.name == "Test Skill"
      assert skill.description == "A test skill for testing"
      assert skill.content =~ "This is the content"
    end

    test "returns nil for missing skill" do
      assert Skills.load(@test_project_dir, "missing.md") == nil
    end
  end

  describe "save/3" do
    test "writes skill to markdown file" do
      skill = %Skills.Skill{
        filename: "new.md",
        name: "New Skill",
        description: "Brand new",
        content: "# New Skill\n\nContent here."
      }

      :ok = Skills.save(@test_project_dir, "new.md", skill)

      loaded = Skills.load(@test_project_dir, "new.md")
      assert loaded.name == "New Skill"
      assert loaded.content =~ "Content here"
    end
  end

  describe "list/1" do
    test "lists all skills in directory" do
      File.write!(Path.join(@skills_dir, "a.md"), "---\nname: A\ndescription: First\n---\n# A")
      File.write!(Path.join(@skills_dir, "b.md"), "---\nname: B\ndescription: Second\n---\n# B")

      skills = Skills.list(@test_project_dir)
      assert length(skills) == 2
      filenames = Enum.map(skills, & &1.filename) |> Enum.sort()
      assert filenames == ["a.md", "b.md"]
    end
  end
end
