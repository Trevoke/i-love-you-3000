defmodule OrchestratorWebWeb.Components.ProjectTabsTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  import Phoenix.Component, only: [sigil_H: 2]

  alias OrchestratorWebWeb.Components.ProjectTabs

  describe "tab_bar/1" do
    test "renders all five tabs" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      assert html =~ "Pipeline"
      assert html =~ "Agents"
      assert html =~ "Skills"
      assert html =~ "Runs"
      assert html =~ "Settings"
    end

    test "highlights the current tab" do
      assigns = %{project_name: "my-project", current_tab: :agents}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      # Current tab should have active styling (border-cyan-400)
      assert html =~ "border-cyan-400"
    end

    test "generates correct links for each tab" do
      assigns = %{project_name: "test-proj", current_tab: :pipeline}
      html = rendered_to_string(~H"<ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />")

      assert html =~ "/projects/test-proj/pipeline"
      assert html =~ "/projects/test-proj/agents"
      assert html =~ "/projects/test-proj/skills"
      assert html =~ "/projects/test-proj/runs"
      assert html =~ "/projects/test-proj/settings"
    end
  end
end
