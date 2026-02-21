defmodule OrchestratorWebWeb.Settings.ProjectSettingsLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.ProjectSettings

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    settings = ProjectSettings.load(project_path)

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:settings, settings)
     |> assign(:form, %{max_workers: settings.max_workers})}
  end

  defp get_project_path(project_name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{project_name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <OrchestratorWebWeb.Components.ProjectLayout.project_layout
      project_name={@project_name}
      current_tab={:settings}
    >
      <div class="p-6">
        <div class="max-w-2xl">
          <h2 class="text-xl font-semibold mb-6">Project Settings</h2>

          <.form for={@form} phx-submit="save" class="space-y-6">
            <div class="bg-gray-800 rounded-lg p-6">
              <h3 class="text-lg font-semibold mb-4">Pipeline Settings</h3>

              <div>
                <label class="block text-sm font-medium text-gray-300 mb-2">
                  Max Workers
                </label>
                <input
                  type="number"
                  name="max_workers"
                  min="1"
                  max="10"
                  value={@form[:max_workers]}
                  class="w-32 px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100"
                />
                <p class="text-sm text-gray-400 mt-1">
                  Maximum parallel agents during fan-out execution
                </p>
              </div>
            </div>

            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
            >
              Save Settings
            </button>
          </.form>
        </div>
      </div>
    </OrchestratorWebWeb.Components.ProjectLayout.project_layout>
    """
  end

  @impl true
  def handle_event("save", %{"max_workers" => max_workers}, socket) do
    workers =
      case Integer.parse(max_workers) do
        {n, _} -> max(1, min(n, 10))
        :error -> socket.assigns.settings.max_workers
      end

    settings = %ProjectSettings{max_workers: workers}

    case ProjectSettings.save(socket.assigns.project_path, settings) do
      :ok ->
        {:noreply,
         socket
         |> assign(:settings, settings)
         |> assign(:form, %{max_workers: workers})
         |> put_flash(:info, "Settings saved")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to save: #{inspect(reason)}")}
    end
  end
end
