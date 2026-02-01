defmodule OrchestratorWebWeb.Components.AgentDetailPanel do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWebWeb.Helpers.Markdown

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:messages, [])
     |> assign(:input, "")
     |> assign(:visible, false)
     |> assign(:node_id, nil)
     |> assign(:container_id, nil)
     |> assign(:status, nil)}
  end

  @impl true
  def update(%{new_message: msg}, socket) do
    messages = socket.assigns.messages ++ [Map.put(msg, :time, format_time())]
    {:ok, assign(socket, :messages, messages)}
  end

  @impl true
  def update(assigns, socket) do
    old_container_id = socket.assigns[:container_id]
    socket = assign(socket, assigns)

    # Load container history if container_id changed
    socket =
      if assigns[:container_id] && assigns[:container_id] != old_container_id do
        load_container_history(socket, assigns.container_id)
      else
        socket
      end

    {:ok, socket}
  end

  defp load_container_history(socket, container_id) do
    # Load from Store if available
    case Orchestrator.Store.get_container(socket.assigns.project_path, container_id) do
      {:ok, container} ->
        messages =
          (container.messages || [])
          |> Enum.map(fn msg ->
            %{role: msg.role, content: msg.content, time: format_datetime(msg.at)}
          end)

        assign(socket, :messages, messages)

      _ ->
        socket
    end
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_agent_panel)
    {:noreply, socket}
  end

  @impl true
  def handle_event("update_input", %{"message" => value}, socket) do
    {:noreply, assign(socket, :input, value)}
  end

  @impl true
  def handle_event("send_correction", _params, socket) do
    message = String.trim(socket.assigns.input)

    if message != "" do
      send(self(), {:send_correction, socket.assigns.node_id, socket.assigns.container_id, message})

      user_msg = %{role: :user, content: message, time: format_time()}
      messages = socket.assigns.messages ++ [user_msg]

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:input, "")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("retry_node", _params, socket) do
    send(self(), {:retry_node, socket.assigns.node_id})
    {:noreply, socket}
  end

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp format_datetime(nil), do: ""

  defp format_datetime(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_time() |> Time.to_string()
  end

  defp can_interact?(status, node_id) do
    node_id != nil and status in [:running, :failed, :stopped, nil]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="agent-detail-panel"
      class={[
        "fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col z-40",
        "transition-transform duration-200",
        not @visible && "translate-x-full"
      ]}
    >
      <%!-- Header --%>
      <div class="px-4 py-3 border-b border-gray-700">
        <div class="flex items-center justify-between">
          <div>
            <h3 class="font-semibold text-gray-100">{@node_id || @container_id || "Agent"}</h3>
            <div class="text-sm text-gray-400">
              {if @container_id, do: String.slice(@container_id, 0..11), else: "Not started"}
            </div>
          </div>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            X
          </button>
        </div>
        <div :if={@status} class={["mt-2 text-sm", status_class(@status)]}>
          Status: {@status}
        </div>
      </div>

      <%!-- Messages --%>
      <div class="flex-1 p-4 overflow-y-auto space-y-3" id="agent-messages">
        <div :if={@messages == []} class="text-gray-400 italic text-center py-8">
          No messages yet
        </div>

        <div
          :for={msg <- @messages}
          class={[
            "rounded-lg p-3 max-w-[85%]",
            msg.role == :user && "bg-blue-600 ml-auto",
            msg.role in [:assistant, :lead] && "bg-gray-700",
            msg.role == :system && "bg-gray-900 text-gray-400 text-sm text-center mx-auto"
          ]}
        >
          <div class="text-sm text-gray-400 mb-1">
            {if msg.role == :user, do: "You", else: "Agent"} . {msg.time}
          </div>
          <div class="text-gray-100 prose-chat">{Markdown.render(msg.content)}</div>
        </div>
      </div>

      <%!-- Message Input (steering for running, correction for failed/stopped) --%>
      <div :if={can_interact?(@status, @node_id)} class="p-4 border-t border-gray-700">
        <form phx-submit="send_correction" phx-target={@myself}>
          <div class="flex gap-2 mb-2">
            <input
              type="text"
              name="message"
              value={@input}
              phx-change="update_input"
              phx-target={@myself}
              placeholder={if @status == :running, do: "Send message...", else: "Send correction..."}
              autocomplete="off"
              class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
            />
            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
            >
              Send
            </button>
          </div>
        </form>
        <button
          :if={@status in [:failed, :stopped, nil]}
          phx-click="retry_node"
          phx-target={@myself}
          class="w-full px-4 py-2 bg-gray-600 hover:bg-gray-700 text-white rounded-lg text-sm"
        >
          Retry Node
        </button>
      </div>

      <%!-- View-only footer for completed nodes --%>
      <div
        :if={@status == :completed}
        class="p-4 border-t border-gray-700 text-center text-gray-400 text-sm"
      >
        Node completed successfully
      </div>
    </div>
    """
  end

  defp status_class(:failed), do: "text-red-400"
  defp status_class(:running), do: "text-blue-400"
  defp status_class(:completed), do: "text-green-400"
  defp status_class(:rebuilding), do: "text-yellow-400"
  defp status_class(_), do: "text-gray-400"
end
