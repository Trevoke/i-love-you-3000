defmodule OrchestratorWebWeb.Components.PipelineStarter do
  use OrchestratorWebWeb, :live_component

  alias Orchestrator.{ExecutionGraph.Persistence, ProjectSettings}

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:available_designs, [])
     |> assign(:selected_design, nil)
     |> assign(:max_workers, 3)}
  end

  @impl true
  def update(%{project_path: project_path} = assigns, socket) do
    designs = Persistence.list_available_designs(project_path)
    settings = ProjectSettings.load(project_path)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:available_designs, designs)
     |> assign(:max_workers, settings.max_workers)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
      <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-lg p-6">
        <div class="flex justify-between items-center mb-4">
          <h2 class="text-xl font-semibold text-gray-100">Select Design Document</h2>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>

        <div class="space-y-4">
          <%= if @available_designs == [] do %>
            <p class="text-gray-400 italic">
              No design documents available. Create one using the brainstorming skill.
            </p>
          <% else %>
            <div class="space-y-2 max-h-64 overflow-y-auto">
              <%= for design <- @available_designs do %>
                <label class="flex items-center gap-3 p-3 rounded-lg bg-gray-700 hover:bg-gray-600 cursor-pointer">
                  <input
                    type="radio"
                    name="design"
                    value={design}
                    checked={@selected_design == design}
                    phx-click="select_design"
                    phx-value-design={design}
                    phx-target={@myself}
                    class="text-blue-500"
                  />
                  <span class="text-gray-100"><%= Path.basename(design) %></span>
                </label>
              <% end %>
            </div>

            <div class="pt-4 border-t border-gray-700">
              <label class="block text-sm font-medium text-gray-300 mb-2">Max Workers</label>
              <input
                type="number"
                name="max_workers"
                min="1"
                max="10"
                value={@max_workers}
                phx-change="update_workers"
                phx-target={@myself}
                class="w-24 px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100"
              />
              <span class="ml-2 text-sm text-gray-400">parallel agents for fan-out</span>
            </div>
          <% end %>
        </div>

        <div class="flex justify-end gap-2 mt-6">
          <button
            phx-click="close"
            phx-target={@myself}
            class="px-4 py-2 rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Cancel
          </button>
          <button
            :if={@selected_design}
            phx-click="start_pipeline"
            phx-target={@myself}
            class="px-4 py-2 rounded-lg bg-green-600 hover:bg-green-700 text-white"
          >
            Start Pipeline
          </button>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("select_design", %{"design" => design}, socket) do
    {:noreply, assign(socket, :selected_design, design)}
  end

  @impl true
  def handle_event("update_workers", %{"max_workers" => value}, socket) do
    workers =
      case Integer.parse(value) do
        {n, _} -> max(1, min(n, 10))
        :error -> socket.assigns.max_workers
      end

    {:noreply, assign(socket, :max_workers, workers)}
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_pipeline_starter)
    {:noreply, socket}
  end

  @impl true
  def handle_event("start_pipeline", _params, socket) do
    send(self(), {:start_pipeline, socket.assigns.selected_design, socket.assigns.max_workers})
    {:noreply, socket}
  end
end
