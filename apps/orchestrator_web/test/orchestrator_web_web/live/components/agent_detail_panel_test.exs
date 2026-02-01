defmodule OrchestratorWebWeb.Components.AgentDetailPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.AgentDetailPanel
  alias Orchestrator.{Container, Store}

  setup do
    # Create a temp project path for store tests
    project_path = Path.join(System.tmp_dir!(), "agent_panel_test_#{:rand.uniform(100_000)}")
    File.mkdir_p!(Path.join(project_path, ".ilyk3k"))

    on_exit(fn -> File.rm_rf(project_path) end)

    {:ok, project_path: project_path}
  end

  describe "update/2 loads history" do
    test "loads container messages from Store when container_id changes", %{project_path: project_path} do
      # Create a container with messages in the Store
      container = %Container{
        id: "agent-history-test",
        docker_id: "ref-123",
        project_id: "test-project",
        codebase_path: project_path,
        started_at: DateTime.utc_now(),
        current_bead: nil,
        status: :terminated,
        type: :worker,
        messages: [
          %{role: :user, content: "Hello agent", at: DateTime.utc_now()},
          %{role: :assistant, content: "Hello! How can I help?", at: DateTime.utc_now()}
        ]
      }

      Store.save_container(project_path, container)

      # Render the panel with that container - messages should be loaded
      html =
        render_component(AgentDetailPanel,
          id: "agent-panel",
          visible: true,
          node_id: "test-node",
          container_id: "agent-history-test",
          status: :terminated,
          messages: [],
          input: "",
          project_path: project_path
        )

      # History should be loaded and displayed
      assert html =~ "Hello agent"
      assert html =~ "Hello! How can I help?"
    end
  end

  describe "render/1" do
    test "renders panel with node info" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-panel",
          visible: true,
          node_id: "prep-image",
          container_id: "agent-abc123",
          status: :running,
          messages: [],
          input: "",
          project_path: "/tmp/test"
        )

      assert html =~ "prep-image"
      assert html =~ "agent-abc1"
    end

    test "shows correction input when failed" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-panel",
          visible: true,
          node_id: "prep-image",
          container_id: "agent-abc123",
          status: :failed,
          messages: [],
          input: "",
          project_path: "/tmp/test"
        )

      assert html =~ "Send correction"
      assert html =~ "Retry Node"
    end

    test "shows message input for running agents" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-panel",
          visible: true,
          node_id: "implement-feature",
          container_id: "agent-abc123",
          status: :running,
          messages: [],
          input: "",
          project_path: "/tmp/test"
        )

      assert html =~ "Send message"
      refute html =~ "Retry Node"
    end

    test "hides correction input when completed" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-panel",
          visible: true,
          node_id: "prep-image",
          container_id: "agent-abc123",
          status: :completed,
          messages: [],
          input: "",
          project_path: "/tmp/test"
        )

      assert html =~ "Node completed successfully"
      refute html =~ "Send correction"
    end
  end

  describe "rendering with nil node_id" do
    test "shows container_id in header when node_id is nil" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-detail-panel",
          visible: true,
          node_id: nil,
          container_id: "agent-img-builder",
          status: :running,
          project_path: "/tmp/test",
          messages: [],
          input: ""
        )

      # Should show container_id since no node_id
      assert html =~ "agent-img-builder"
      # Should NOT have retry button (no node to retry)
      refute html =~ "Retry Node"
    end

    test "hides correction input when node_id is nil" do
      html =
        render_component(AgentDetailPanel,
          id: "agent-detail-panel",
          visible: true,
          node_id: nil,
          container_id: "agent-img-builder",
          status: :failed,
          project_path: "/tmp/test",
          messages: [],
          input: ""
        )

      # Should NOT have correction input (no node to send corrections to)
      refute html =~ "Send correction"
    end
  end
end
