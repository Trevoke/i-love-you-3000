defmodule OrchestratorWebWeb.Components.ProjectLayoutTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  import Phoenix.Component, only: [sigil_H: 2]

  alias OrchestratorWebWeb.Components.ProjectLayout

  describe "project_layout/1" do
    test "renders header with project name" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>Tab content here</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "my-project"
      assert html =~ "Orchestrator"
    end

    test "renders tab bar" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>content</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "Pipeline"
      assert html =~ "Agents"
      assert html =~ "Skills"
      assert html =~ "Runs"
      assert html =~ "Settings"
    end

    test "renders inner content" do
      assigns = %{project_name: "my-project", current_tab: :pipeline}

      html =
        rendered_to_string(~H"""
        <ProjectLayout.project_layout project_name={@project_name} current_tab={@current_tab}>
          <p>My unique tab content</p>
        </ProjectLayout.project_layout>
        """)

      assert html =~ "My unique tab content"
    end
  end
end
