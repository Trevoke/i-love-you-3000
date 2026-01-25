defmodule OrchestratorWebWeb.Components.AgentDetailPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.AgentDetailPanel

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
end
