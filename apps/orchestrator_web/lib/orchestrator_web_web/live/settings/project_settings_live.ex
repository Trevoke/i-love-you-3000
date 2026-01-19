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
    <div class="min-h-screen bg-gray-900 text-white p-8">
      <div class="max-w-2xl mx-auto">
        <div class="mb-4">
          <a href={"/projects/#{@project_name}"} class="text-gray-400 hover:text-white text-sm">
            ← Back to Dashboard
          </a>
        </div>

        <h1 class="text-2xl font-bold mb-8">Project Settings</h1>

        <.form for={@form} phx-submit="save" class="space-y-6">
          <div class="bg-gray-800 rounded-lg p-6">
            <h2 class="text-lg font-semibold mb-4">Pipeline Settings</h2>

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

          <div class="flex gap-2">
            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
            >
              Save Settings
            </button>
          </div>
        </.form>

        <div class="mt-8 pt-8 border-t border-gray-700">
          <h2 class="text-lg font-semibold mb-4">Other Settings</h2>
          <a
            href={"/projects/#{@project_name}/settings/agents"}
            class="text-blue-400 hover:text-blue-300"
          >
            Agent Configurations →
          </a>
        </div>
      </div>
    </div>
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
