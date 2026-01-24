defmodule OrchestratorWebWeb.Components.ChatPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.ChatPanel

  describe "render" do
    test "chat input has autofocus to prevent space-closing bug" do
      # Render the component in isolation
      html =
        render_component(ChatPanel,
          id: "chat-panel",
          project_name: "test-project"
        )

      # The input should have phx-mounted with JS.focus() to auto-focus on mount
      # This prevents the header button from retaining focus and closing on space
      assert html =~ ~r/phx-mounted/
    end
  end

  describe "markdown rendering" do
    test "renders markdown bold text as HTML" do
      html =
        render_component(ChatPanel,
          id: "chat-panel",
          project_name: "test-project",
          lead_container: nil,
          lead_active: false,
          messages: [%{role: :user, content: "Hello **world**", time: "12:00:00"}]
        )

      # Should render bold markdown as <strong> tag
      assert html =~ "<strong>world</strong>"
    end

    test "renders markdown code blocks" do
      html =
        render_component(ChatPanel,
          id: "chat-panel",
          project_name: "test-project",
          lead_container: nil,
          lead_active: false,
          messages: [
            %{
              role: :assistant,
              content: "Try this:\n```elixir\nIO.puts(\"hi\")\n```",
              time: "12:00:00"
            }
          ]
        )

      # Should render code block with <pre> and <code>
      assert html =~ "<code"
      assert html =~ "IO.puts"
    end

    test "renders markdown links" do
      html =
        render_component(ChatPanel,
          id: "chat-panel",
          project_name: "test-project",
          lead_container: nil,
          lead_active: false,
          messages: [
            %{role: :lead, content: "Check [this link](https://example.com)", time: "12:00:00"}
          ]
        )

      # Should render link as <a> tag
      assert html =~ ~r/<a[^>]*href="https:\/\/example.com"/
    end

    test "renders markdown lists" do
      html =
        render_component(ChatPanel,
          id: "chat-panel",
          project_name: "test-project",
          lead_container: nil,
          lead_active: false,
          messages: [%{role: :user, content: "Items:\n- one\n- two\n- three", time: "12:00:00"}]
        )

      # Should render as unordered list
      assert html =~ "<ul>"
      assert html =~ "<li>"
    end
  end
end
