defmodule OrchestratorWebWeb.ProjectPickerLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWeb.RecentProjects

  @impl true
  def mount(_params, _session, socket) do
    projects = RecentProjects.list()

    {:ok,
     socket
     |> assign(:projects, projects)
     |> assign(:project_input, "")
     |> assign(:pending_create, nil)}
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
        # Ask user if they want to create the directory
        {:noreply, assign(socket, :pending_create, %{name: name, path: path})}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("confirm_create", _params, socket) do
    %{name: name, path: path} = socket.assigns.pending_create

    # Create the directory
    File.mkdir_p!(path)
    RecentProjects.add(path)

    {:noreply,
     socket
     |> assign(:pending_create, nil)
     |> push_navigate(to: ~p"/projects/#{name}")}
  end

  @impl true
  def handle_event("cancel_create", _params, socket) do
    {:noreply, assign(socket, :pending_create, nil)}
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

          <%= if @pending_create do %>
            <div class="mt-4 p-4 bg-gray-700 rounded-lg border border-yellow-600">
              <p class="text-gray-100 mb-3">
                Directory not found: <code class="text-yellow-400">{@pending_create.path}</code>
              </p>
              <p class="text-gray-300 mb-4">Create new project?</p>
              <div class="flex gap-2">
                <button
                  phx-click="confirm_create"
                  class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
                >
                  Create
                </button>
                <button
                  phx-click="cancel_create"
                  class="px-4 py-2 bg-gray-600 hover:bg-gray-500 text-gray-200 rounded-lg"
                >
                  Cancel
                </button>
              </div>
            </div>
          <% end %>
        </.panel>
      </div>
    </div>
    """
  end
end
