defmodule OrchestratorWebWeb.PipelineLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWebWeb.Components.ProjectLayout

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, assign(socket, :project_name, project_name)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ProjectLayout.project_layout project_name={@project_name} current_tab={:pipeline}>
      <div class="p-6 text-gray-400">Pipeline editor — coming soon</div>
    </ProjectLayout.project_layout>
    """
  end
end
