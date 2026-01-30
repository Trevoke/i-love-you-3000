defmodule OrchestratorWebWeb.Components.PipelineProgress do
  use OrchestratorWebWeb, :live_component

  alias Orchestrator.WorkUnit

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:selected_unit, nil)
     |> assign(:show_stop_confirm, false)
     |> assign(:collapsed, MapSet.new())}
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
        <%= if has_units?(assigns) do %>
          <div class="flex items-center gap-2 text-sm">
            <span class={"px-2 py-1 rounded #{status_color(@run_status)}"}>
              <%= status_label(@run_status) %>
            </span>
            <button
              :if={@run_status == :running}
              phx-click="request_stop_pipeline"
              phx-target={@myself}
              class="px-2 py-1 rounded bg-red-600 hover:bg-red-700 text-white text-xs"
            >
              Stop
            </button>
            <button
              :if={@run_status == :paused}
              phx-click="approve_checkpoint"
              phx-target={@myself}
              class="px-2 py-1 rounded bg-yellow-600 hover:bg-yellow-700 text-white text-xs"
            >
              Approve &amp; Continue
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

      <%= if has_units?(assigns) do %>
        <div class="space-y-1">
          <%= for node <- build_tree(@units) do %>
            <.tree_node
              node={node}
              units={@units}
              selected={@selected_unit}
              collapsed={@collapsed}
              myself={@myself}
              depth={0}
            />
          <% end %>
        </div>
      <% else %>
        <p class="text-gray-400 italic">No active pipeline</p>
      <% end %>
    </div>
    """
  end

  # Build a tree structure from flat units map
  # Returns list of root-level tree nodes (units with no parent)
  defp build_tree(units) do
    # Group children by parent
    children_map =
      units
      |> Map.values()
      |> Enum.group_by(& &1.parent)

    # Start with root-level units (no parent)
    roots = Map.get(children_map, nil, [])

    topo_sort(roots)
    |> Enum.map(fn unit -> build_tree_node(unit, children_map) end)
  end

  defp build_tree_node(unit, children_map) do
    children = Map.get(children_map, unit.id, [])

    # Partition children into bead (have data["bead_id"]) and standalone
    {bead_children, standalone} =
      Enum.split_with(children, fn child ->
        is_binary(child.data["bead_id"])
      end)

    if bead_children == [] do
      # No bead children: render flat as before (backwards compatible)
      child_nodes =
        topo_sort(children)
        |> Enum.map(fn child -> build_tree_node(child, children_map) end)

      %{unit: unit, children: child_nodes, bead_groups: []}
    else
      # Group bead children by bead_id
      grouped =
        bead_children
        |> Enum.group_by(fn child -> child.data["bead_id"] end)

      # Sort bead groups by first unit's ID (stable ordering)
      bead_groups =
        grouped
        |> Enum.sort_by(fn {_bead_id, units_in_group} ->
          units_in_group |> Enum.map(& &1.id) |> Enum.min()
        end)
        |> Enum.map(fn {bead_id, units_in_group} ->
          # Get bead_title from the first unit that has one
          bead_title =
            Enum.find_value(units_in_group, bead_id, fn u ->
              u.data["bead_title"]
            end)

          # Topo-sort chain within this bead group, then build tree nodes
          sorted_children =
            topo_sort(units_in_group)
            |> Enum.map(fn child -> build_tree_node(child, children_map) end)

          %{bead_id: bead_id, bead_title: bead_title, children: sorted_children}
        end)

      # Standalone children rendered after bead groups
      standalone_nodes =
        topo_sort(standalone)
        |> Enum.map(fn child -> build_tree_node(child, children_map) end)

      %{unit: unit, children: standalone_nodes, bead_groups: bead_groups}
    end
  end

  # Topological sort using Kahn's algorithm
  # Units with no (local) blocked_by come first
  defp topo_sort([]), do: []

  defp topo_sort(units_list) do
    ids = MapSet.new(units_list, & &1.id)
    unit_map = Map.new(units_list, &{&1.id, &1})

    # In-degree: count of blocked_by refs within this subset
    in_degree =
      Map.new(units_list, fn u ->
        deg = Enum.count(u.blocked_by, &(&1 in ids))
        {u.id, deg}
      end)

    # Adjacency: if B blocked_by A, then A -> B
    adjacency =
      Enum.reduce(units_list, %{}, fn u, acc ->
        Enum.reduce(u.blocked_by, acc, fn dep_id, acc2 ->
          if dep_id in ids do
            Map.update(acc2, dep_id, [u.id], &[u.id | &1])
          else
            acc2
          end
        end)
      end)

    do_topo_sort(in_degree, adjacency, unit_map, [])
  end

  defp do_topo_sort(in_degree, _adjacency, _unit_map, result)
       when map_size(in_degree) == 0 do
    result
  end

  defp do_topo_sort(in_degree, adjacency, unit_map, result) do
    # Find nodes with in-degree 0
    zeroes =
      in_degree
      |> Enum.filter(fn {_id, deg} -> deg == 0 end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    if zeroes == [] do
      # Remaining nodes have cycles - append them sorted by ID
      remaining = Map.keys(in_degree) |> Enum.sort()
      result ++ Enum.map(remaining, &Map.get(unit_map, &1))
    else
      new_result = result ++ Enum.map(zeroes, &Map.get(unit_map, &1))

      # Remove zeroes and reduce in-degrees of neighbors
      new_in_degree = Map.drop(in_degree, zeroes)

      new_in_degree =
        Enum.reduce(zeroes, new_in_degree, fn zero_id, acc ->
          neighbors = Map.get(adjacency, zero_id, [])

          Enum.reduce(neighbors, acc, fn n_id, acc2 ->
            if Map.has_key?(acc2, n_id) do
              Map.update!(acc2, n_id, &max(&1 - 1, 0))
            else
              acc2
            end
          end)
        end)

      do_topo_sort(new_in_degree, adjacency, unit_map, new_result)
    end
  end

  defp tree_node(assigns) do
    ~H"""
    <div style={"margin-left: #{@depth * 16}px"}>
      <%= if has_children?(@node) do %>
        <%!-- Parent grouping with collapse toggle --%>
        <div
          class={"flex items-center gap-2 p-2 rounded-lg cursor-pointer hover:bg-gray-700/50 transition-all #{parent_classes(@node, @units)}"}
        >
          <button
            phx-click="toggle_collapse"
            phx-value-id={@node.unit.id}
            phx-target={@myself}
            class="text-gray-400 text-xs w-4"
          >
            <%= if MapSet.member?(@collapsed, @node.unit.id), do: raw("&#9654;"), else: raw("&#9660;") %>
          </button>
          <div class={"w-2 h-2 rounded-full #{status_dot_color(@node.unit.status)}"}></div>
          <div class="flex-1">
            <span class="font-medium text-gray-100 text-sm"><%= @node.unit.title || @node.unit.id %></span>
            <span class="text-xs text-gray-500 ml-2"><%= parent_progress(@node, @units) %></span>
          </div>
        </div>
        <%!-- Children (if expanded) --%>
        <div :if={!MapSet.member?(@collapsed, @node.unit.id)}>
          <%!-- Bead groups (if any) --%>
          <%= for group <- Map.get(@node, :bead_groups, []) do %>
            <div style={"margin-left: #{(@depth + 1) * 16}px"} class="my-1">
              <div class="text-xs text-gray-400 font-medium py-1 px-2">
                <%= group.bead_title %>
              </div>
              <.tree_node
                :for={child <- group.children}
                node={child}
                units={@units}
                selected={@selected}
                collapsed={@collapsed}
                myself={@myself}
                depth={@depth + 2}
              />
            </div>
          <% end %>
          <%!-- Non-bead children after bead groups --%>
          <.tree_node
            :for={child <- @node.children}
            node={child}
            units={@units}
            selected={@selected}
            collapsed={@collapsed}
            myself={@myself}
            depth={@depth + 1}
          />
        </div>
      <% else %>
        <%!-- Leaf unit --%>
        <.unit_box
          unit={@node.unit}
          selected={@selected == @node.unit.id}
          myself={@myself}
        />
      <% end %>
    </div>
    """
  end

  # Leaf unit box
  defp unit_box(assigns) do
    ~H"""
    <div
      phx-click="select_unit"
      phx-value-id={@unit.id}
      phx-target={@myself}
      class={"flex items-center gap-3 p-2 rounded-lg cursor-pointer border-2 transition-all #{unit_classes(@unit.status, @selected)}"}
    >
      <div class={"w-2 h-2 rounded-full #{status_dot_color(@unit.status)}"}></div>
      <div class="flex-1">
        <div class="font-medium text-gray-100 text-sm"><%= @unit.title || @unit.id %></div>
        <div :if={@unit.type} class="text-xs text-gray-500"><%= @unit.type %></div>
      </div>
      <div :if={@unit.status == :running} class="text-blue-400">
        <span class="animate-pulse text-xs">*</span>
      </div>
      <div :if={blocked?(@unit)} class="text-xs text-gray-500">
        blocked
      </div>
    </div>
    """
  end

  defp has_children?(node) do
    node.children != [] or Map.get(node, :bead_groups, []) != []
  end

  defp has_units?(assigns) do
    case Map.get(assigns, :units) do
      units when is_map(units) and map_size(units) > 0 -> true
      _ -> false
    end
  end

  defp blocked?(%WorkUnit{status: :pending, blocked_by: deps}) when deps != [], do: true
  defp blocked?(_), do: false

  defp parent_classes(node, units) do
    children = WorkUnit.children(node.unit.id, units)
    any_running = Enum.any?(children, &(&1.status == :running))
    any_failed = Enum.any?(children, &(&1.status == :failed))
    all_complete = Enum.all?(children, &(&1.status in [:completed, :failed]))

    cond do
      any_running -> "bg-blue-900/20"
      any_failed and all_complete -> "bg-red-900/20"
      all_complete -> "bg-green-900/20"
      true -> ""
    end
  end

  defp parent_progress(node, units) do
    children = WorkUnit.children(node.unit.id, units)
    total = length(children)
    done = Enum.count(children, &(&1.status in [:completed, :failed]))
    "#{done}/#{total}"
  end

  defp unit_classes(status, selected) do
    base = if selected, do: "border-blue-500", else: "border-transparent"

    case status do
      :running -> "#{base} bg-blue-900/30"
      :completed -> "#{base} bg-green-900/30"
      :failed -> "#{base} bg-red-900/30"
      _ -> "#{base} bg-gray-700/50"
    end
  end

  defp status_dot_color(:running), do: "bg-blue-500 animate-pulse"
  defp status_dot_color(:completed), do: "bg-green-500"
  defp status_dot_color(:failed), do: "bg-red-500"
  defp status_dot_color(_), do: "bg-gray-500"

  defp status_color(:running), do: "bg-blue-600 text-blue-100"
  defp status_color(:completed), do: "bg-green-600 text-green-100"
  defp status_color(:failed), do: "bg-red-600 text-red-100"
  defp status_color(:pending), do: "bg-gray-600 text-gray-100"
  defp status_color(:rebuilding), do: "bg-yellow-600 text-yellow-100"
  defp status_color(:paused), do: "bg-yellow-600 text-yellow-100"
  defp status_color(_), do: "bg-gray-600 text-gray-100"

  defp status_label(:running), do: "Running"
  defp status_label(:completed), do: "Completed"
  defp status_label(:failed), do: "Failed"
  defp status_label(:pending), do: "Pending"
  defp status_label(:rebuilding), do: "Rebuilding"
  defp status_label(:paused), do: "Approval Required"
  defp status_label(_), do: "Unknown"

  @impl true
  def handle_event("select_unit", %{"id" => id}, socket) do
    send(self(), {:open_agent_panel, id})
    {:noreply, assign(socket, :selected_unit, id)}
  end

  @impl true
  def handle_event("toggle_collapse", %{"id" => id}, socket) do
    collapsed = socket.assigns.collapsed

    collapsed =
      if MapSet.member?(collapsed, id) do
        MapSet.delete(collapsed, id)
      else
        MapSet.put(collapsed, id)
      end

    {:noreply, assign(socket, :collapsed, collapsed)}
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
