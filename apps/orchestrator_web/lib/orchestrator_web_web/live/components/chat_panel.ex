defmodule OrchestratorWebWeb.Components.ChatPanel do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWebWeb.Components.SidePanelComponents

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:messages, [])
     |> assign(:input, "")
     |> assign(:lead_container, nil)
     |> assign(:lead_active, false)
     |> assign(:history_loaded, false)
     |> assign(:thinking, nil)
     |> assign(:visible, false)}
  end

  @impl true
  def update(%{new_message: msg}, socket) do
    # New message from parent via send_update - append to messages list
    # Clear thinking status when we get a real message
    messages = socket.assigns.messages ++ [Map.put(msg, :time, format_time())]

    {:ok,
     socket
     |> assign(:messages, messages)
     |> assign(:thinking, nil)}
  end

  @impl true
  def update(%{thinking: status}, socket) do
    # Update thinking status from parent
    {:ok, assign(socket, :thinking, status)}
  end

  @impl true
  def update(%{reset: true}, socket) do
    # Reset chat panel state - clear messages and history
    {:ok,
     socket
     |> assign(:messages, [])
     |> assign(:input, "")
     |> assign(:lead_container, nil)
     |> assign(:lead_active, false)
     |> assign(:history_loaded, false)
     |> assign(:thinking, nil)}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    # Load conversation history from container on first update (if not already loaded)
    socket =
      if not socket.assigns.history_loaded and socket.assigns[:lead_container] do
        container = socket.assigns.lead_container

        history_messages =
          (container.messages || [])
          |> Enum.map(fn msg ->
            %{
              role: msg.role,
              content: msg.content,
              time: format_datetime(msg.at)
            }
          end)

        socket
        |> assign(:messages, history_messages)
        |> assign(:history_loaded, true)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("update_input", %{"message" => value}, socket) do
    {:noreply, assign(socket, :input, value)}
  end

  @impl true
  def handle_event("send_message", _params, socket) do
    message = String.trim(socket.assigns.input)

    if message != "" do
      # Add user message to list
      user_msg = %{role: :user, content: message, time: format_time()}
      messages = socket.assigns.messages ++ [user_msg]

      # Send to parent to handle actual sending
      send(self(), {:send_chat, message})

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:input, "")
       |> assign(:thinking, "Thinking...")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_chat)
    {:noreply, socket}
  end

  @impl true
  def handle_event("resume_session", _params, socket) do
    case socket.assigns.lead_container do
      %{session_id: session_id} when is_binary(session_id) ->
        send(self(), {:revive_lead, session_id})
        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def add_message(socket, role, content) do
    msg = %{role: role, content: content, time: format_time()}
    assign(socket, :messages, socket.assigns.messages ++ [msg])
  end

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp format_datetime(nil), do: ""

  defp format_datetime(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_time() |> Time.to_string()
  end

  defp can_resume?(assigns) do
    container = assigns[:lead_container]

    not assigns.lead_active and
      container != nil and
      is_binary(container.session_id)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="chat-panel-root">
    <SidePanelComponents.panel_shell
      id="chat-panel-container"
      visible={@visible}
      close_event="close"
      close_target={@myself}
      resizable={true}
      storage_key="chat-panel-width"
    >
      <:header>
        <h3 class="font-semibold text-gray-100">Chat with Lead</h3>
      </:header>

      <SidePanelComponents.message_list
        id="chat-messages"
        messages={@messages}
        auto_scroll={true}
        role_labels={%{user: "You", lead: "Lead", assistant: "Lead"}}
      >
        <:before_messages>
          <div :if={@messages == [] and not can_resume?(assigns)} class="text-gray-400 italic text-center py-8">
            Start a conversation with the lead agent
          </div>

          <div :if={can_resume?(assigns)} class="bg-gray-700 rounded-lg p-4 text-center space-y-2">
            <p class="text-gray-300">Previous conversation found</p>
            <button
              phx-click="resume_session"
              phx-target={@myself}
              class="px-4 py-2 bg-green-600 hover:bg-green-700 text-white rounded-lg"
            >
              Resume Session
            </button>
            <p class="text-gray-500 text-xs">or start a new conversation below</p>
          </div>
        </:before_messages>
        <:after_messages>
          <SidePanelComponents.thinking_indicator status={@thinking} />
        </:after_messages>
      </SidePanelComponents.message_list>

      <:footer>
        <form phx-submit="send_message" phx-target={@myself} class="p-4 border-t border-gray-700">
          <div class="flex gap-2">
            <input
              type="text"
              name="message"
              id="chat-input"
              value={@input}
              phx-change="update_input"
              phx-target={@myself}
              phx-mounted={JS.focus()}
              placeholder="Type a message..."
              autocomplete="off"
              class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
            />
            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
            >
              ⏎
            </button>
          </div>
        </form>
      </:footer>
    </SidePanelComponents.panel_shell>
    </div>
    """
  end
end
