defmodule OrchestratorWebWeb.Settings.AgentsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.AgentConfig

  setup do
    test_base_dir =
      Path.join(System.tmp_dir!(), "agents_live_test_#{System.unique_integer([:positive])}")

    project_dir = Path.join(test_base_dir, "test-project")

    # Create project structure
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/agents"))
    File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000/skills"))
    File.write!(Path.join(project_dir, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)

    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  describe "agent form fields" do
    test "new agent form shows requires_approval checkbox", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      # Click New Agent button
      view |> element("button", "New Agent") |> render_click()

      html = render(view)
      assert html =~ "Requires Approval"
      assert html =~ ~s(name="requires_approval")
    end

    test "new agent form shows on_failure_prompt field", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button", "New Agent") |> render_click()

      html = render(view)
      assert html =~ "On Failure Prompt"
      assert html =~ ~s(name="on_failure_prompt")
    end

    test "requires_approval defaults to unchecked", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button", "New Agent") |> render_click()

      # The checkbox should not have checked attribute by default
      html = render(view)
      refute html =~ ~s(name="requires_approval" checked)
    end
  end

  describe "saving agent with new fields" do
    test "saves agent with requires_approval=true", %{conn: conn, project_dir: project_dir} do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button", "New Agent") |> render_click()

      # Submit form with requires_approval checked
      view
      |> form("form", %{
        "name" => "test-agent",
        "type" => "worker",
        "system_prompt" => "Test prompt",
        "requires_approval" => "true"
      })
      |> render_submit()

      # Verify the config was saved with requires_approval
      {:ok, config} = AgentConfig.load("test-agent", project_dir)
      assert config.requires_approval == true
    end

    test "saves agent with requires_approval=false when unchecked", %{
      conn: conn,
      project_dir: project_dir
    } do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button", "New Agent") |> render_click()

      # Submit form without requires_approval
      view
      |> form("form", %{
        "name" => "test-agent-2",
        "type" => "worker",
        "system_prompt" => "Test prompt"
      })
      |> render_submit()

      {:ok, config} = AgentConfig.load("test-agent-2", project_dir)
      assert config.requires_approval == false
    end

    test "saves agent with on_failure_prompt", %{conn: conn, project_dir: project_dir} do
      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button", "New Agent") |> render_click()

      view
      |> form("form", %{
        "name" => "test-agent-3",
        "type" => "worker",
        "system_prompt" => "Test prompt",
        "on_failure_prompt" => "Please try again with a different approach"
      })
      |> render_submit()

      {:ok, config} = AgentConfig.load("test-agent-3", project_dir)
      assert config.on_failure_prompt == "Please try again with a different approach"
    end
  end

  describe "editing existing agent" do
    test "can save edits to existing agent", %{conn: conn, project_dir: project_dir} do
      # Create an agent first
      config = %AgentConfig{
        name: "editable-agent",
        type: :worker,
        system_prompt: "Original prompt",
        skills: [],
        requires_approval: false
      }

      AgentConfig.save(config, project_dir)

      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      # Click Edit
      view |> element("button[phx-value-name=editable-agent]", "Edit") |> render_click()

      # Submit form with updated values
      view
      |> form("form", %{
        "type" => "worker",
        "system_prompt" => "Updated prompt",
        "requires_approval" => "true"
      })
      |> render_submit()

      # Verify the config was updated
      {:ok, updated} = AgentConfig.load("editable-agent", project_dir)
      assert updated.system_prompt == "Updated prompt"
      assert updated.requires_approval == true
    end
  end

  describe "editing agent with new fields" do
    test "edit form shows current requires_approval value", %{
      conn: conn,
      project_dir: project_dir
    } do
      # Create an agent with requires_approval=true
      config = %AgentConfig{
        name: "approval-agent",
        type: :worker,
        system_prompt: "Test",
        skills: [],
        requires_approval: true
      }

      AgentConfig.save(config, project_dir)

      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      # Click Edit on the agent
      view |> element("button[phx-value-name=approval-agent]", "Edit") |> render_click()

      html = render(view)
      # Checkbox should be checked
      assert html =~ ~s(name="requires_approval")
      assert html =~ "checked"
    end

    test "edit form shows current on_failure_prompt value", %{
      conn: conn,
      project_dir: project_dir
    } do
      config = %AgentConfig{
        name: "failure-agent",
        type: :worker,
        system_prompt: "Test",
        skills: [],
        on_failure_prompt: "Custom failure message"
      }

      AgentConfig.save(config, project_dir)

      {:ok, view, _html} = live(conn, "/projects/test-project/settings/agents")

      view |> element("button[phx-value-name=failure-agent]", "Edit") |> render_click()

      html = render(view)
      assert html =~ "Custom failure message"
    end
  end
end
