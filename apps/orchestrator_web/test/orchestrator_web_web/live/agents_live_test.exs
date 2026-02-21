defmodule OrchestratorWebWeb.AgentsLiveTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias Orchestrator.{AgentConfig, DAG}

  setup do
    test_base_dir = System.tmp_dir!() |> Path.join("agents_tab_test_#{:rand.uniform(100_000)}")
    project_dir = Path.join(test_base_dir, "test-project")

    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/agents"))
    File.mkdir_p!(Path.join(project_dir, ".ilyk3k/skills"))
    File.write!(Path.join(project_dir, ".ilyk3k/dag.json"), ~s({"nodes":[],"edges":[]}))

    Application.put_env(:orchestrator_web, :projects_base_path, test_base_dir)
    on_exit(fn -> File.rm_rf(test_base_dir) end)

    %{project_dir: project_dir}
  end

  test "renders with project layout and Agents tab active", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/projects/test-project/agents")
    assert html =~ "Agents"
    assert html =~ "test-project"
    assert html =~ "New Agent"
  end

  test "lists existing agent configs", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "my-agent", type: :worker, system_prompt: "hello"}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "my-agent"
    assert html =~ "worker"
  end

  test "shows pipeline usage for agents", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "implement", type: :worker, system_prompt: "impl"}, project_dir)

    dag = %DAG{
      nodes: [%DAG.Node{id: "impl-node", name: "Implement", agent_config: "implement"}],
      edges: []
    }
    DAG.save(project_dir, dag)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "impl-node"
  end

  test "shows 'Not used' for agents not in pipeline", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "unused-agent", type: :worker, system_prompt: "hi"}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")
    html = render(view)

    assert html =~ "Not used"
  end

  test "can create a new agent", %{conn: conn, project_dir: project_dir} do
    {:ok, view, _html} = live(conn, "/projects/test-project/agents")

    view |> element("button", "New Agent") |> render_click()

    view
    |> form("form", %{
      "name" => "new-test-agent",
      "type" => "worker",
      "system_prompt" => "Test prompt"
    })
    |> render_submit()

    {:ok, config} = AgentConfig.load("new-test-agent", project_dir)
    assert config.type == :worker
    assert config.system_prompt == "Test prompt"
  end

  test "can delete an agent", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "delete-me", type: :worker, system_prompt: "bye"}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")

    view |> element("button[phx-value-name=delete-me]", "Delete") |> render_click()

    html = render(view)
    refute html =~ "delete-me"
  end

  test "can duplicate an agent", %{conn: conn, project_dir: project_dir} do
    AgentConfig.save(%AgentConfig{name: "original", type: :worker, system_prompt: "original prompt", skills: ["tdd"]}, project_dir)

    {:ok, view, _html} = live(conn, "/projects/test-project/agents")

    view |> element("button[phx-value-name=original]", "Duplicate") |> render_click()

    html = render(view)
    # Duplicate should create a form pre-filled with the original's data
    assert html =~ "original prompt"
  end
end
