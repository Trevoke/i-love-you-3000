defmodule OrchestratorWebWeb.ProjectPickerLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWeb.RecentProjects

  @impl true
  def mount(_params, _session, socket) do
    projects = RecentProjects.list()

    {:ok,
     socket
     |> assign(:projects, projects)
     |> assign(:project_input, "")}
  end

  @impl true
  def handle_event("select_project", %{"name" => name}, socket) do
    RecentProjects.add(get_project_path(name))
    {:noreply, push_navigate(socket, to: ~p"/projects/#{name}")}
  end

  @impl true
  def handle_event("update_input", %{"project_name" => value}, socket) do
    {:noreply, assign(socket, :project_input, value)}
  end

  @impl true
  def handle_event("open_project", _params, socket) do
    name = socket.assigns.project_input |> String.trim()

    if name != "" do
      path = get_project_path(name)

      if File.dir?(path) do
        RecentProjects.add(path)
        {:noreply, push_navigate(socket, to: ~p"/projects/#{name}")}
      else
        {:noreply, put_flash(socket, :error, "Directory not found: #{path}")}
      end
    else
      {:noreply, socket}
    end
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  defp format_timestamp(nil), do: ""
  defp format_timestamp(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _} ->
        now = DateTime.utc_now()
        diff = DateTime.diff(now, dt, :second)

        cond do
          diff < 3600 -> "#{div(diff, 60)}m ago"
          diff < 86400 -> "#{div(diff, 3600)}h ago"
          true -> "#{div(diff, 86400)}d ago"
        end

      _ ->
        ""
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col items-center justify-center p-8">
      <h1 class="text-4xl font-bold text-gray-100 mb-12">Orchestrator</h1>

      <div class="w-full max-w-xl space-y-6">
        <.panel title="Recent Projects">
          <div :if={@projects == []} class="text-gray-400 italic">
            No recent projects
          </div>
          <div :if={@projects != []} class="space-y-2">
            <button
              :for={project <- @projects}
              phx-click="select_project"
              phx-value-name={Path.basename(project.path)}
              class="w-full text-left px-4 py-3 rounded-lg hover:bg-gray-700 transition-colors flex justify-between items-center"
            >
              <span class="flex items-center gap-2">
                <span class="text-gray-400">📁</span>
                <span class="text-gray-100">{Path.basename(project.path)}</span>
              </span>
              <span class="text-gray-500 text-sm">{format_timestamp(project.timestamp)}</span>
            </button>
          </div>
        </.panel>

        <.panel title="Open Project">
          <form phx-submit="open_project" class="flex gap-2">
            <input
              type="text"
              name="project_name"
              value={@project_input}
              phx-change="update_input"
              phx-debounce="100"
              placeholder="project-name"
              class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
            />
            <.button type="submit">Open</.button>
          </form>
          <p class="mt-2 text-sm text-gray-500">
            Projects are loaded from ~/src/projects/
          </p>
        </.panel>
      </div>
    </div>
    """
  end
end
