defmodule OrchestratorWebWeb.Components.PipelineProgress do
  use OrchestratorWebWeb, :live_component

  @impl true
  def mount(socket) do
    {:ok, assign(socket, :selected_node, nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, assign(socket, assigns)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="bg-gray-800 rounded-lg border border-gray-700 p-4">
      <div class="flex justify-between items-center mb-4">
        <h3 class="text-lg font-semibold text-gray-100">Pipeline Progress</h3>
        <div :if={@run} class="text-sm">
          <span class={"px-2 py-1 rounded #{status_color(@run.status)}"}>
            <%= status_label(@run.status) %>
          </span>
        </div>
      </div>

      <%= if @run do %>
        <div class="space-y-2">
          <%= for item <- @items do %>
            <%= if item.type == :node do %>
              <.node_box
                node={item.node}
                status={node_status(item.node.id, @run)}
                selected={@selected_node == item.node.id}
                myself={@myself}
              />
            <% else %>
              <.fan_marker type={item.type} />
            <% end %>
          <% end %>
        </div>

        <div :if={@run.status == :paused} class="mt-4 p-3 bg-yellow-900/50 rounded-lg border border-yellow-700">
          <p class="text-yellow-200 text-sm mb-2">Awaiting approval for: <%= @run.current_node %></p>
          <button
            phx-click="approve_checkpoint"
            phx-target={@myself}
            class="px-3 py-1 rounded bg-yellow-600 hover:bg-yellow-700 text-white text-sm"
          >
            Approve & Continue
          </button>
        </div>
      <% else %>
        <p class="text-gray-400 italic">No active pipeline</p>
      <% end %>
    </div>
    """
  end

  defp node_box(assigns) do
    ~H"""
    <div
      phx-click="select_node"
      phx-value-id={@node.id}
      phx-target={@myself}
      class={"flex items-center gap-3 p-3 rounded-lg cursor-pointer border-2 transition-all #{node_classes(@status, @selected)}"}
    >
      <div class={"w-3 h-3 rounded-full #{status_dot_color(@status)}"}></div>
      <div class="flex-1">
        <div class="font-medium text-gray-100"><%= @node.name %></div>
        <div class="text-sm text-gray-400"><%= @node.description %></div>
      </div>
      <div :if={@status == :running} class="text-blue-400">
        <span class="animate-pulse">*</span>
      </div>
    </div>
    """
  end

  defp fan_marker(assigns) do
    ~H"""
    <div class="flex items-center justify-center py-2">
      <div class={"px-3 py-1 rounded text-xs #{fan_classes(@type)}"}>
        <%= if @type == :fan_out, do: "Fan Out", else: "Fan In" %>
      </div>
    </div>
    """
  end

  defp node_status(node_id, run) do
    cond do
      node_id == run.current_node and run.status == :running -> :running
      node_id == run.current_node and run.status == :paused -> :awaiting_approval
      node_id in run.completed_nodes -> :completed
      true -> :pending
    end
  end

  defp node_classes(status, selected) do
    base = if selected, do: "border-blue-500", else: "border-transparent"

    case status do
      :running -> "#{base} bg-blue-900/30"
      :completed -> "#{base} bg-green-900/30"
      :awaiting_approval -> "#{base} bg-yellow-900/30 animate-pulse"
      :failed -> "#{base} bg-red-900/30"
      _ -> "#{base} bg-gray-700"
    end
  end

  defp status_dot_color(:running), do: "bg-blue-500 animate-pulse"
  defp status_dot_color(:completed), do: "bg-green-500"
  defp status_dot_color(:awaiting_approval), do: "bg-yellow-500"
  defp status_dot_color(:failed), do: "bg-red-500"
  defp status_dot_color(_), do: "bg-gray-500"

  defp status_color(:running), do: "bg-blue-600 text-blue-100"
  defp status_color(:paused), do: "bg-yellow-600 text-yellow-100"
  defp status_color(:completed), do: "bg-green-600 text-green-100"
  defp status_color(:failed), do: "bg-red-600 text-red-100"
  defp status_color(_), do: "bg-gray-600 text-gray-100"

  defp status_label(:running), do: "Running"
  defp status_label(:paused), do: "Awaiting Approval"
  defp status_label(:completed), do: "Completed"
  defp status_label(:failed), do: "Failed"
  defp status_label(_), do: "Unknown"

  defp fan_classes(:fan_out), do: "bg-purple-900 text-purple-200 border border-purple-700"
  defp fan_classes(:fan_in), do: "bg-indigo-900 text-indigo-200 border border-indigo-700"

  @impl true
  def handle_event("select_node", %{"id" => id}, socket) do
    {:noreply, assign(socket, :selected_node, id)}
  end

  @impl true
  def handle_event("approve_checkpoint", _params, socket) do
    send(self(), :approve_pipeline_checkpoint)
    {:noreply, socket}
  end
end
