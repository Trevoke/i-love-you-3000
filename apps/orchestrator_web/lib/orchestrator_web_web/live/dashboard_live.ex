defmodule OrchestratorWebWeb.DashboardLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWebWeb.Components.DAGEditor

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)

    # Subscribe to project events
    if connected?(socket) do
      Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_name}")
    end

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:connection_status, :connecting)
     |> assign(:agents, [])
     |> assign(:activity, [])
     |> assign(:chat_open, false)
     |> assign(:dag_editor_open, false)}
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <%!-- Header --%>
      <header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">|</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
        <div class="flex items-center gap-4">
          <button
            phx-click="toggle_dag_editor"
            class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Edit Pipeline
          </button>
          <button
            phx-click="toggle_chat"
            class="px-4 py-2 text-sm rounded-lg bg-blue-600 hover:bg-blue-700 text-white"
          >
            Chat
          </button>
        </div>
      </header>

      <%!-- Main content --%>
      <main class="flex-1 p-6 space-y-6">
        <%!-- DAG Progress --%>
        <.panel title="DAG Progress">
          <div class="text-gray-400 italic">No active pipeline</div>
        </.panel>

        <%!-- Activity Feed --%>
        <.panel title="Activity">
          <div :if={@activity == []} class="text-gray-400 italic">
            No activity yet
          </div>
          <div :if={@activity != []} class="space-y-2 max-h-96 overflow-y-auto">
            <div :for={event <- @activity} class="text-sm font-mono">
              <span class="text-gray-500">{event.time}</span>
              <span class="text-cyan-400">[{event.agent}]</span>
              <span class="text-gray-300">{event.message}</span>
            </div>
          </div>
        </.panel>
      </main>

      <%!-- Chat slide-out panel placeholder --%>
      <div
        :if={@chat_open}
        class="fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col"
      >
        <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
          <h3 class="font-semibold text-gray-100">Chat with Lead</h3>
          <button phx-click="toggle_chat" class="text-gray-400 hover:text-gray-200">X</button>
        </div>
        <div class="flex-1 p-4 overflow-y-auto">
          <p class="text-gray-400 italic">Chat implementation coming soon...</p>
        </div>
        <div class="p-4 border-t border-gray-700">
          <input
            type="text"
            placeholder="Type a message..."
            class="w-full px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500"
          />
        </div>
      </div>

      <%!-- DAG Editor Modal --%>
      <.live_component
        :if={@dag_editor_open}
        module={DAGEditor}
        id="dag-editor"
        project_path={@project_path}
      />
    </div>
    """
  end

  @impl true
  def handle_event("toggle_chat", _params, socket) do
    {:noreply, assign(socket, :chat_open, !socket.assigns.chat_open)}
  end

  @impl true
  def handle_event("toggle_dag_editor", _params, socket) do
    {:noreply, assign(socket, :dag_editor_open, !socket.assigns.dag_editor_open)}
  end

  @impl true
  def handle_info(:close_dag_editor, socket) do
    {:noreply, assign(socket, :dag_editor_open, false)}
  end

  # PubSub handlers
  @impl true
  def handle_info({:sandbox_output, container_id, output}, socket) do
    event = %{
      time: format_time(),
      agent: String.slice(container_id, 0..7),
      message: format_output(output)
    }

    {:noreply, assign(socket, :activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info({:agent_spawned, container}, socket) do
    agent = %{id: container.id, type: to_string(container.type), status: "running"}

    event = %{
      time: format_time(),
      agent: "system",
      message: "Agent spawned: #{container.type}"
    }

    {:noreply,
     socket
     |> assign(:agents, [agent | socket.assigns.agents])
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info({:agent_stopped, container_id}, socket) do
    event = %{
      time: format_time(),
      agent: "system",
      message: "Agent stopped: #{String.slice(container_id, 0..7)}"
    }

    {:noreply,
     socket
     |> assign(:agents, Enum.reject(socket.assigns.agents, &(&1.id == container_id)))
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp format_output(%{"type" => "assistant", "message" => msg}) do
    text = get_in(msg, ["content", Access.at(0), "text"]) || ""
    "Assistant: #{String.slice(text, 0..60)}..."
  end

  defp format_output(%{"type" => "tool_use", "name" => name}) do
    "Tool: #{name}"
  end

  defp format_output(%{"type" => type}) do
    "#{type}"
  end

  defp format_output(_), do: "..."
end
