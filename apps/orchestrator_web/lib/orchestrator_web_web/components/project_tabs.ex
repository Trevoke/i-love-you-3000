defmodule OrchestratorWebWeb.Components.ProjectTabs do
  use Phoenix.Component

  @tabs [
    {:pipeline, "Pipeline"},
    {:agents, "Agents"},
    {:skills, "Skills"},
    {:runs, "Runs"},
    {:settings, "Settings"}
  ]

  attr :project_name, :string, required: true
  attr :current_tab, :atom, required: true

  def tab_bar(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <nav class="flex gap-1 px-6 bg-gray-800 border-b border-gray-700">
      <.tab_link
        :for={{tab_id, label} <- @tabs}
        tab={tab_id}
        label={label}
        current={@current_tab}
        href={tab_href(@project_name, tab_id)}
      />
    </nav>
    """
  end

  attr :tab, :atom, required: true
  attr :label, :string, required: true
  attr :current, :atom, required: true
  attr :href, :string, required: true

  defp tab_link(assigns) do
    ~H"""
    <.link
      navigate={@href}
      class={[
        "px-4 py-3 text-sm font-medium border-b-2 -mb-px transition-colors",
        if(@tab == @current,
          do: "border-cyan-400 text-cyan-400",
          else: "border-transparent text-gray-400 hover:text-gray-200 hover:border-gray-600"
        )
      ]}
    >
      {@label}
    </.link>
    """
  end

  defp tab_href(project_name, tab_id) do
    "/projects/#{project_name}/#{tab_id}"
  end
end
