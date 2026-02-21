defmodule OrchestratorWebWeb.SkillsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias OrchestratorWeb.Skills
  alias OrchestratorWeb.Skills.Skill
  alias Orchestrator.AgentConfig

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("skills_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Skills tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/skills")
    assert html =~ "Skills"
    assert html =~ "test-project"
  end

  test "lists existing skills", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "test-skill", %Skill{
      filename: "test-skill",
      name: "Test Skill",
      description: "A test skill",
      content: "# Test\n\nDo the test thing."
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")
    html = render(view)

    assert html =~ "Test Skill"
    assert html =~ "A test skill"
  end

  test "shows agent usage for skills", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "my-skill", %Skill{
      filename: "my-skill", name: "My Skill", description: "desc", content: "content"
    })
    AgentConfig.save(%AgentConfig{
      name: "impl-agent", type: :worker, system_prompt: "hi", skills: ["my-skill"]
    }, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")
    html = render(view)

    assert html =~ "impl-agent"
  end

  test "shows 'Not used' for skills not referenced by any agent", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "orphan-skill", %Skill{
      filename: "orphan-skill", name: "Orphan Skill", description: "lonely", content: "content"
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")
    html = render(view)

    assert html =~ "Not used"
  end

  test "clicking a skill expands its content", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "expand-skill", %Skill{
      filename: "expand-skill", name: "Expand Skill", description: "desc",
      content: "# Detailed Instructions\n\nStep one: do the thing."
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")

    html = view |> element("[phx-click='toggle_skill'][phx-value-name='expand-skill']") |> render_click()

    assert html =~ "Detailed Instructions"
    assert html =~ "Step one: do the thing"
  end

  test "can create a new skill", %{conn: conn, project_dir: project_dir} do
    {:ok, view, _html} = live(conn, "/projects/test-project/skills")

    view |> element("button", "Create Skill") |> render_click()

    view
    |> form("form", %{
      "name" => "new-skill",
      "description" => "A brand new skill",
      "content" => "# Instructions\n\nDo something cool."
    })
    |> render_submit()

    skill = Skills.load(project_dir, "new-skill")
    assert skill.name == "new-skill"
    assert skill.description == "A brand new skill"
    assert skill.content =~ "Do something cool"
  end

  test "can delete a skill", %{conn: conn, project_dir: project_dir} do
    Skills.save(project_dir, "delete-me", %Skill{
      filename: "delete-me", name: "Delete Me", description: "doomed", content: "gone"
    })

    {:ok, view, _html} = live(conn, "/projects/test-project/skills")

    view |> element("button[phx-value-name=delete-me]", "Delete") |> render_click()

    html = render(view)
    refute html =~ "Delete Me"
  end
end
