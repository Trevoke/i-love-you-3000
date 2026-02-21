defmodule OrchestratorWebWeb.Components.ProjectLayout do
  use Phoenix.Component

  alias OrchestratorWebWeb.Components.ProjectTabs

  attr :project_name, :string, required: true
  attr :current_tab, :atom, required: true
  slot :inner_block, required: true

  def project_layout(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <header class="bg-gray-800 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">|</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
      </header>
      <ProjectTabs.tab_bar project_name={@project_name} current_tab={@current_tab} />
      <div class="flex-1 flex flex-col">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
