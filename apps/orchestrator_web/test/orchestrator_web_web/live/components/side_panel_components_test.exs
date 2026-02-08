defmodule OrchestratorWebWeb.Components.SidePanelComponentsTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.SidePanelComponents

  describe "panel_shell/1" do
    test "renders with visible=true (no translate-x-full)" do
      html =
        render_component(&SidePanelComponents.panel_shell/1,
          id: "test-panel",
          visible: true,
          close_event: "close",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "body" end}]
        )

      assert html =~ "test-panel"
      refute html =~ "translate-x-full"
      assert html =~ "✕"
    end

    test "renders with visible=false (has translate-x-full)" do
      html =
        render_component(&SidePanelComponents.panel_shell/1,
          id: "test-panel",
          visible: false,
          close_event: "close",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "body" end}]
        )

      assert html =~ "translate-x-full"
    end

    test "includes ResizablePanel hook when resizable" do
      html =
        render_component(&SidePanelComponents.panel_shell/1,
          id: "test-panel",
          visible: true,
          resizable: true,
          storage_key: "my-panel-width",
          close_event: "close",
          inner_block: [%{__slot__: :inner_block, inner_block: fn _, _ -> "body" end}]
        )

      assert html =~ "ResizablePanel"
      assert html =~ "my-panel-width"
      assert html =~ "data-resize-handle"
    end
  end

  describe "message_bubble/1" do
    test "renders user message with blue styling" do
      html =
        render_component(&SidePanelComponents.message_bubble/1,
          message: %{role: :user, content: "Hello", time: "12:00:00"}
        )

      assert html =~ "bg-blue-600"
      assert html =~ "You"
      assert html =~ "Hello"
    end

    test "renders assistant message with gray styling" do
      html =
        render_component(&SidePanelComponents.message_bubble/1,
          message: %{role: :assistant, content: "Hi there", time: "12:00:01"}
        )

      assert html =~ "bg-gray-700"
      assert html =~ "Agent"
      assert html =~ "Hi there"
    end

    test "renders system message with dark styling" do
      html =
        render_component(&SidePanelComponents.message_bubble/1,
          message: %{role: :system, content: "System notice", time: "12:00:02"}
        )

      assert html =~ "bg-gray-900"
      assert html =~ "System notice"
    end

    test "supports custom role labels" do
      html =
        render_component(&SidePanelComponents.message_bubble/1,
          message: %{role: :lead, content: "Hi", time: "12:00:00"},
          role_labels: %{lead: "Lead Agent"}
        )

      assert html =~ "Lead Agent"
    end
  end

  describe "thinking_indicator/1" do
    test "renders spinner with status text" do
      html =
        render_component(&SidePanelComponents.thinking_indicator/1,
          status: "Using Bash..."
        )

      assert html =~ "animate-spin"
      assert html =~ "Using Bash..."
    end

    test "renders nothing when status is nil" do
      html =
        render_component(&SidePanelComponents.thinking_indicator/1,
          status: nil
        )

      refute html =~ "animate-spin"
    end
  end

  describe "message_list/1" do
    test "renders messages with auto_scroll hook" do
      html =
        render_component(&SidePanelComponents.message_list/1,
          id: "test-messages",
          auto_scroll: true,
          messages: [
            %{role: :user, content: "Hello", time: "12:00:00"},
            %{role: :assistant, content: "Hi", time: "12:00:01"}
          ]
        )

      assert html =~ "ChatAutoScroll"
      assert html =~ "Hello"
      assert html =~ "Hi"
    end

    test "shows empty state when no messages" do
      html =
        render_component(&SidePanelComponents.message_list/1,
          id: "test-messages",
          messages: []
        )

      assert html =~ "No messages yet"
    end
  end
end
