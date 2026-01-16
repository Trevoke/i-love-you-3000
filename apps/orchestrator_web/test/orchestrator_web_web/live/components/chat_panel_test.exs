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
end
