defmodule OrchestratorWebWeb.Components.PipelineProgress do
  use OrchestratorWebWeb, :live_component

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ParallelGroup
  alias OrchestratorWebWeb.Components.ParallelGroupPanel

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:selected_node, nil)
     |> assign(:show_stop_confirm, false)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, assign(socket, assigns)}
  end

  @impl true
  def render(assigns) do
    # Compute active parallel groups and their entry/non-entry node types
    {active_groups, group_entry_nodes, group_non_entry_types} =
      if has_graph?(assigns) do
        compute_parallel_group_info(get_graph(assigns))
      else
        {%{}, %{}, MapSet.new()}
      end

    assigns =
      assigns
      |> assign(:active_groups, active_groups)
      |> assign(:group_entry_nodes, group_entry_nodes)
      |> assign(:group_non_entry_types, group_non_entry_types)

    ~H"""
    <div class="bg-gray-800 rounded-lg border border-gray-700 p-4">
      <div class="flex justify-between items-center mb-4">
        <h3 class="text-lg font-semibold text-gray-100">Pipeline Progress</h3>
        <%= if has_graph?(assigns) do %>
          <% graph = get_graph(assigns) %>
          <div class="flex items-center gap-2 text-sm">
            <span class={"px-2 py-1 rounded #{status_color(ExecutionGraph.status(graph))}"}>
              <%= status_label(ExecutionGraph.status(graph)) %>
            </span>
            <button
              :if={ExecutionGraph.status(graph) == :running}
              phx-click="request_stop_pipeline"
              phx-target={@myself}
              class="px-2 py-1 rounded bg-red-600 hover:bg-red-700 text-white text-xs"
            >
              Stop
            </button>
          </div>
        <% end %>
      </div>

      <%!-- Stop Confirmation Modal --%>
      <div :if={@show_stop_confirm} class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
        <div class="bg-gray-800 rounded-lg border border-gray-700 p-6 max-w-sm">
          <h4 class="text-lg font-semibold text-gray-100 mb-2">Stop Pipeline?</h4>
          <p class="text-gray-400 text-sm mb-4">
            This will stop the current worker and mark the pipeline as failed.
          </p>
          <div class="flex gap-2 justify-end">
            <button
              phx-click="cancel_stop_pipeline"
              phx-target={@myself}
              class="px-3 py-1 rounded bg-gray-600 hover:bg-gray-700 text-white text-sm"
            >
              Cancel
            </button>
            <button
              phx-click="confirm_stop_pipeline"
              phx-target={@myself}
              class="px-3 py-1 rounded bg-red-600 hover:bg-red-700 text-white text-sm"
            >
              Confirm
            </button>
          </div>
        </div>
      </div>

      <%= if has_graph?(assigns) do %>
        <div class="space-y-2">
          <%= for node <- sorted_nodes(get_graph(assigns)), node != nil do %>
            <%= cond do %>
              <% Map.has_key?(@group_entry_nodes, node.node_type) -> %>
                <% group_id = @group_entry_nodes[node.node_type] %>
                <% group = @active_groups[group_id] %>
                <ParallelGroupPanel.render
                  group={group}
                  expanded={true}
                  nodes={get_group_nodes(get_graph(assigns), group)}
                />
              <% MapSet.member?(@group_non_entry_types, node.node_type) -> %>
                <%!-- Skip non-entry nodes in active groups - shown inside the panel --%>
              <% true -> %>
                <.graph_node_box
                  node={node}
                  selected={@selected_node == node.id}
                  myself={@myself}
                />
            <% end %>
          <% end %>
        </div>
      <% else %>
        <p class="text-gray-400 italic">No active pipeline</p>
      <% end %>
    </div>
    """
  end

  # Compute which parallel groups are active and their entry/non-entry node types
  defp compute_parallel_group_info(%ExecutionGraph{parallel_groups: parallel_groups} = graph) do
    # Active groups are those with work units
    active_groups =
      parallel_groups
      |> Enum.filter(fn {_id, group} -> map_size(group.work_units) > 0 end)
      |> Map.new()

    # Map entry_node type -> group_id for active groups
    group_entry_nodes =
      active_groups
      |> Enum.map(fn {group_id, group} -> {group.entry_node, group_id} end)
      |> Map.new()

    # Collect non-entry node types for active groups (to skip rendering them separately)
    group_non_entry_types =
      active_groups
      |> Enum.flat_map(fn {_id, group} ->
        get_group_nodes(graph, group)
        |> Enum.reject(&(&1 == group.entry_node))
      end)
      |> MapSet.new()

    {active_groups, group_entry_nodes, group_non_entry_types}
  end

  # Get list of node types in a parallel group (from entry to exit, following edges)
  defp get_group_nodes(%ExecutionGraph{} = graph, %ParallelGroup{} = group) do
    find_path_node_types(graph, group.entry_node, group.exit_node)
  end

  # Find all node types on the path from entry to exit
  defp find_path_node_types(%ExecutionGraph{nodes: nodes, edges: edges}, entry_type, exit_type) do
    # Build adjacency by node_type
    type_adjacency =
      edges
      |> Enum.reject(&is_nil(&1.to))
      |> Enum.map(fn edge ->
        from_node = Map.get(nodes, edge.from)
        to_node = Map.get(nodes, edge.to)
        {from_node && from_node.node_type, to_node && to_node.node_type}
      end)
      |> Enum.reject(fn {from, to} -> is_nil(from) or is_nil(to) end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    # Traverse from entry_type collecting node types until we hit exit_type
    traverse_path([entry_type], type_adjacency, exit_type, [], MapSet.new())
  end

  defp traverse_path([], _adjacency, _exit_type, acc, _visited), do: Enum.reverse(acc)

  defp traverse_path([current | rest], adjacency, exit_type, acc, visited) do
    if current in visited do
      traverse_path(rest, adjacency, exit_type, acc, visited)
    else
      new_acc = [current | acc]
      new_visited = MapSet.put(visited, current)

      if current == exit_type do
        # Reached exit, don't traverse further from this node
        traverse_path(rest, adjacency, exit_type, new_acc, new_visited)
      else
        successors = Map.get(adjacency, current, [])
        traverse_path(rest ++ successors, adjacency, exit_type, new_acc, new_visited)
      end
    end
  end

  # Check if we have a graph (new mode)
  defp has_graph?(assigns) do
    case Map.get(assigns, :graph) do
      %ExecutionGraph{} -> true
      _ -> false
    end
  end

  # Safe accessor for graph (returns nil if not present)
  defp get_graph(assigns), do: Map.get(assigns, :graph)

  # Sort execution graph nodes topologically for display
  defp sorted_nodes(%ExecutionGraph{nodes: nodes, edges: edges, root_node: root_node}) do
    # Build adjacency list (from -> [to])
    adjacency =
      edges
      |> Enum.reject(&is_nil(&1.to))
      |> Enum.group_by(& &1.from, & &1.to)

    # Traverse from root in BFS order
    traverse_topo([root_node], adjacency, nodes, [], MapSet.new())
  end

  defp traverse_topo([], _adjacency, _nodes, acc, _visited), do: Enum.reverse(acc)

  defp traverse_topo([node_id | rest], adjacency, nodes, acc, visited) do
    if node_id in visited do
      traverse_topo(rest, adjacency, nodes, acc, visited)
    else
      node = Map.get(nodes, node_id)
      successors = Map.get(adjacency, node_id, [])

      traverse_topo(
        rest ++ successors,
        adjacency,
        nodes,
        [node | acc],
        MapSet.put(visited, node_id)
      )
    end
  end

  # Graph node box - uses node.status directly
  defp graph_node_box(assigns) do
    ~H"""
    <div
      phx-click="select_node"
      phx-value-id={@node.id}
      phx-target={@myself}
      class={"flex items-center gap-3 p-3 rounded-lg cursor-pointer border-2 transition-all #{node_classes(@node.status, @selected)}"}
    >
      <div class={"w-3 h-3 rounded-full #{status_dot_color(@node.status)}"}></div>
      <div class="flex-1">
        <div class="font-medium text-gray-100"><%= @node.node_type %></div>
        <div class="text-sm text-gray-400"><%= @node.agent_config %></div>
      </div>
      <div :if={@node.status == :running} class="text-blue-400">
        <span class="animate-pulse">*</span>
      </div>
    </div>
    """
  end

  defp node_classes(status, selected) do
    base = if selected, do: "border-blue-500", else: "border-transparent"

    case status do
      :running -> "#{base} bg-blue-900/30"
      :completed -> "#{base} bg-green-900/30"
      :awaiting_approval -> "#{base} bg-yellow-900/30 animate-pulse"
      :failed -> "#{base} bg-red-900/30"
      :rebuilding -> "#{base} bg-yellow-900/30"
      _ -> "#{base} bg-gray-700"
    end
  end

  defp status_dot_color(:running), do: "bg-blue-500 animate-pulse"
  defp status_dot_color(:completed), do: "bg-green-500"
  defp status_dot_color(:awaiting_approval), do: "bg-yellow-500"
  defp status_dot_color(:failed), do: "bg-red-500"
  defp status_dot_color(:rebuilding), do: "bg-yellow-500 animate-spin"
  defp status_dot_color(_), do: "bg-gray-500"

  defp status_color(:running), do: "bg-blue-600 text-blue-100"
  defp status_color(:completed), do: "bg-green-600 text-green-100"
  defp status_color(:failed), do: "bg-red-600 text-red-100"
  defp status_color(:pending), do: "bg-gray-600 text-gray-100"
  defp status_color(:rebuilding), do: "bg-yellow-600 text-yellow-100"
  defp status_color(_), do: "bg-gray-600 text-gray-100"

  defp status_label(:running), do: "Running"
  defp status_label(:completed), do: "Completed"
  defp status_label(:failed), do: "Failed"
  defp status_label(:pending), do: "Pending"
  defp status_label(:rebuilding), do: "Rebuilding"
  defp status_label(_), do: "Unknown"

  @impl true
  def handle_event("select_node", %{"id" => id}, socket) do
    # Send to parent to open detail panel
    send(self(), {:open_agent_panel, id})
    {:noreply, assign(socket, :selected_node, id)}
  end

  @impl true
  def handle_event("approve_checkpoint", _params, socket) do
    send(self(), :approve_pipeline_checkpoint)
    {:noreply, socket}
  end

  @impl true
  def handle_event("request_stop_pipeline", _params, socket) do
    {:noreply, assign(socket, :show_stop_confirm, true)}
  end

  @impl true
  def handle_event("cancel_stop_pipeline", _params, socket) do
    {:noreply, assign(socket, :show_stop_confirm, false)}
  end

  @impl true
  def handle_event("confirm_stop_pipeline", _params, socket) do
    send(self(), :stop_pipeline)
    {:noreply, assign(socket, :show_stop_confirm, false)}
  end
end
