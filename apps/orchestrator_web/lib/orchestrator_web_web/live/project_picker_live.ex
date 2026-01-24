defmodule OrchestratorWebWeb.ProjectPickerLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWeb.RecentProjects

  @impl true
  def mount(_params, _session, socket) do
    projects = RecentProjects.list()
    home_dir = System.user_home!()

    {:ok,
     socket
     |> assign(:projects, projects)
     |> assign(:project_input, "")
     |> assign(:pending_create, nil)
     |> assign(:browser_open, false)
     |> assign(:browser_path, home_dir)
     |> assign(:browser_entries, [])
     |> assign(:edit_mode, false)
     |> assign(:selected_paths, MapSet.new())}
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

  @impl true
  def handle_event("toggle_edit_mode", _params, socket) do
    {:noreply,
     socket
     |> assign(:edit_mode, !socket.assigns.edit_mode)
     |> assign(:selected_paths, MapSet.new())}
  end

  @impl true
  def handle_event("toggle_project_selection", %{"path" => path}, socket) do
    selected = socket.assigns.selected_paths

    updated =
      if MapSet.member?(selected, path) do
        MapSet.delete(selected, path)
      else
        MapSet.put(selected, path)
      end

    {:noreply, assign(socket, :selected_paths, updated)}
  end

  @impl true
  def handle_event("toggle_select_all", _params, socket) do
    projects = socket.assigns.projects
    selected = socket.assigns.selected_paths
    all_paths = MapSet.new(projects, & &1.path)

    updated =
      if MapSet.equal?(selected, all_paths) do
        MapSet.new()
      else
        all_paths
      end

    {:noreply, assign(socket, :selected_paths, updated)}
  end

  @impl true
  def handle_event("delete_selected", _params, socket) do
    selected = socket.assigns.selected_paths
    paths_to_remove = MapSet.to_list(selected)

    RecentProjects.remove(paths_to_remove)
    projects = RecentProjects.list()

    {:noreply,
     socket
     |> assign(:projects, projects)
     |> assign(:edit_mode, false)
     |> assign(:selected_paths, MapSet.new())}
  end

  # Directory browser events
  @impl true
  def handle_event("open_browser", _params, socket) do
    path = socket.assigns.browser_path
    entries = list_directories(path)

    {:noreply,
     socket
     |> assign(:browser_open, true)
     |> assign(:browser_entries, entries)}
  end

  @impl true
  def handle_event("close_browser", _params, socket) do
    {:noreply, assign(socket, :browser_open, false)}
  end

  @impl true
  def handle_event("browse_to", %{"path" => path}, socket) do
    entries = list_directories(path)

    {:noreply,
     socket
     |> assign(:browser_path, path)
     |> assign(:browser_entries, entries)}
  end

  @impl true
  def handle_event("browse_up", _params, socket) do
    parent = Path.dirname(socket.assigns.browser_path)
    entries = list_directories(parent)

    {:noreply,
     socket
     |> assign(:browser_path, parent)
     |> assign(:browser_entries, entries)}
  end

  @impl true
  def handle_event("select_directory", %{"path" => path}, socket) do
    RecentProjects.add(path)
    name = Path.basename(path)

    {:noreply,
     socket
     |> assign(:browser_open, false)
     |> push_navigate(to: ~p"/projects/#{name}")}
  end

  defp list_directories(path) do
    case File.ls(path) do
      {:ok, entries} ->
        entries
        |> Enum.map(fn name -> Path.join(path, name) end)
        |> Enum.filter(&File.dir?/1)
        |> Enum.reject(fn p -> String.starts_with?(Path.basename(p), ".") end)
        |> Enum.sort()
        |> Enum.map(fn p -> %{name: Path.basename(p), path: p} end)

      {:error, _} ->
        []
    end
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  defp select_all_state(projects, selected_paths) do
    all_paths = MapSet.new(projects, & &1.path)
    selected_count = MapSet.size(MapSet.intersection(selected_paths, all_paths))
    total_count = length(projects)

    cond do
      selected_count == 0 -> :none
      selected_count == total_count -> :all
      true -> :some
    end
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
        <div class="bg-gray-800 rounded-lg border border-gray-700">
          <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
            <div class="flex items-center">
              <input
                :if={@edit_mode}
                type="checkbox"
                phx-click="toggle_select_all"
                phx-hook="IndeterminateCheckbox"
                checked={select_all_state(@projects, @selected_paths) == :all}
                data-indeterminate={to_string(select_all_state(@projects, @selected_paths) == :some)}
                id="select-all-checkbox"
                class="w-4 h-4 mr-2 rounded bg-gray-700 border-gray-600 text-blue-500"
              />
              <h3 class="font-semibold text-gray-100">Recent Projects</h3>
            </div>
            <button
              :if={@projects != [] and not @edit_mode}
              phx-click="toggle_edit_mode"
              class="text-gray-400 hover:text-gray-200 px-2"
              title="Edit list"
            >
              ✎
            </button>
            <button
              :if={@edit_mode}
              phx-click="toggle_edit_mode"
              class="text-blue-400 hover:text-blue-300 px-2 text-sm font-medium"
            >
              Done
            </button>
          </div>
          <div class="p-4">
            <div :if={@projects == []} class="text-gray-400 italic">
              No recent projects
            </div>
            <div :if={@projects != []} class="space-y-2">
              <%= if @edit_mode do %>
                <button
                  :for={project <- @projects}
                  phx-click="toggle_project_selection"
                  phx-value-path={project.path}
                  class={"w-full text-left px-4 py-3 rounded-lg transition-colors flex justify-between items-center #{if MapSet.member?(@selected_paths, project.path), do: "bg-gray-600", else: "hover:bg-gray-700"}"}
                >
                  <span class="flex items-center gap-2">
                    <span class={"w-4 h-4 border rounded mr-2 flex items-center justify-center #{if MapSet.member?(@selected_paths, project.path), do: "bg-blue-500 border-blue-500", else: "border-gray-500"}"}>
                      <%= if MapSet.member?(@selected_paths, project.path) do %>
                        <span class="text-white text-xs">✓</span>
                      <% end %>
                    </span>
                    <span class="text-gray-400">📁</span>
                    <span class="text-gray-100">{Path.basename(project.path)}</span>
                  </span>
                  <span class="text-gray-500 text-sm">{format_timestamp(project.timestamp)}</span>
                </button>
              <% else %>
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
              <% end %>
            </div>
          </div>
          <div :if={@edit_mode} class="px-4 py-3 border-t border-gray-700 flex items-center justify-between">
            <button
              phx-click="toggle_edit_mode"
              class="px-3 py-1 text-gray-400 hover:text-gray-200 text-sm"
            >
              Cancel
            </button>
            <button
              phx-click="delete_selected"
              class="px-3 py-1 bg-red-600 hover:bg-red-700 text-white rounded text-sm disabled:opacity-50"
              disabled={MapSet.size(@selected_paths) == 0}
            >
              Delete Selected ({MapSet.size(@selected_paths)})
            </button>
          </div>
        </div>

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
          <div class="mt-3 flex items-center gap-3">
            <button
              phx-click="open_browser"
              class="px-4 py-2 bg-gray-700 hover:bg-gray-600 text-gray-300 rounded-lg text-sm"
            >
              Browse...
            </button>
            <span class="text-sm text-gray-500">
              or type a name from ~/src/projects/
            </span>
          </div>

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

      <%!-- Directory Browser Modal --%>
      <%= if @browser_open do %>
        <div class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
          <div class="bg-gray-800 rounded-lg shadow-xl w-full max-w-2xl max-h-[80vh] flex flex-col">
            <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
              <h3 class="font-semibold text-gray-100">Select Project Directory</h3>
              <button phx-click="close_browser" class="text-gray-400 hover:text-gray-200">
                ✕
              </button>
            </div>

            <div class="px-4 py-2 border-b border-gray-700 flex items-center gap-2">
              <button
                phx-click="browse_up"
                class="px-3 py-1 bg-gray-700 hover:bg-gray-600 text-gray-300 rounded text-sm"
              >
                ↑ Up
              </button>
              <code class="text-gray-400 text-sm truncate flex-1">{@browser_path}</code>
            </div>

            <div class="flex-1 overflow-y-auto p-2">
              <div :if={@browser_entries == []} class="text-gray-400 italic p-4 text-center">
                No subdirectories
              </div>
              <div :if={@browser_entries != []} class="space-y-1">
                <div :for={entry <- @browser_entries} class="flex items-center gap-2">
                  <button
                    phx-click="browse_to"
                    phx-value-path={entry.path}
                    class="flex-1 text-left px-3 py-2 rounded hover:bg-gray-700 text-gray-300 flex items-center gap-2"
                  >
                    <span class="text-gray-500">📁</span>
                    <span>{entry.name}</span>
                  </button>
                  <button
                    phx-click="select_directory"
                    phx-value-path={entry.path}
                    class="px-3 py-1 bg-blue-600 hover:bg-blue-700 text-white rounded text-sm"
                  >
                    Select
                  </button>
                </div>
              </div>
            </div>

            <div class="px-4 py-3 border-t border-gray-700 flex justify-between items-center">
              <span class="text-gray-500 text-sm">Click folder to browse, Select to open project</span>
              <button
                phx-click="select_directory"
                phx-value-path={@browser_path}
                class="px-4 py-2 bg-green-600 hover:bg-green-700 text-white rounded-lg text-sm"
              >
                Use Current Directory
              </button>
            </div>
          </div>
        </div>
      <% end %>
    </div>
    """
  end
end
