defmodule OrchestratorWebWeb.Components.DAGEditor do
  use OrchestratorWebWeb, :live_component

  alias Orchestrator.DAG
  alias Orchestrator.AgentConfig

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:items, [])
     |> assign(:editing_node, nil)
     |> assign(:available_configs, [])}
  end

  @impl true
  def update(%{project_path: project_path} = assigns, socket) do
    dag = DAG.load(project_path)
    items = DAG.list_items(dag)
    configs = AgentConfig.list(project_path)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:dag, dag)
     |> assign(:items, items)
     |> assign(:available_configs, configs)}
  end

  @impl true
  def handle_event("add_node", _params, socket) do
    id = "node-#{:rand.uniform(100_000)}"

    node = %DAG.Node{
      id: id,
      name: "New Node",
      description: "Description here",
      agent_config: nil,
      prompt: nil
    }

    dag = %{socket.assigns.dag | nodes: socket.assigns.dag.nodes ++ [node]}
    dag = add_edge_to_end(dag, id)

    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("add_fan_out", _params, socket) do
    dag = socket.assigns.dag

    # Find last edge and mark it as fan_out
    edges =
      case List.last(dag.edges) do
        nil -> []
        edge -> List.replace_at(dag.edges, -1, %{edge | fan_out: true})
      end

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("add_fan_in", _params, socket) do
    dag = socket.assigns.dag

    # Find last edge and mark it as fan_in
    edges =
      case List.last(dag.edges) do
        nil -> []
        edge -> List.replace_at(dag.edges, -1, %{edge | fan_in: true})
      end

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("edit_node", %{"id" => id}, socket) do
    node = Enum.find(socket.assigns.dag.nodes, &(&1.id == id))

    if node do
      {:noreply, assign(socket, editing_node: node)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("save_node", params, socket) do
    node = socket.assigns.editing_node

    if node do
      updated_node = %{
        node
        | name: params["name"] || node.name,
          description: params["description"] || node.description,
          agent_config:
            case params["agent_config"] do
              "" -> nil
              val -> val
            end,
          prompt:
            case params["prompt"] do
              "" -> nil
              val -> val
            end
      }

      nodes =
        Enum.map(socket.assigns.dag.nodes, fn n ->
          if n.id == node.id, do: updated_node, else: n
        end)

      dag = %{socket.assigns.dag | nodes: nodes}
      DAG.save(socket.assigns.project_path, dag)
      items = DAG.list_items(dag)

      {:noreply,
       socket
       |> assign(dag: dag, items: items, editing_node: nil)}
    else
      {:noreply, assign(socket, editing_node: nil)}
    end
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, editing_node: nil)}
  end

  @impl true
  def handle_event("delete_item", %{"id" => id}, socket) do
    dag = socket.assigns.dag

    cond do
      # Remove fan_out marker
      String.starts_with?(id, "fan_out_") ->
        node_id = String.replace_prefix(id, "fan_out_", "")

        edges =
          Enum.map(dag.edges, fn edge ->
            if edge.from == node_id, do: %{edge | fan_out: false}, else: edge
          end)

        dag = %{dag | edges: edges}
        DAG.save(socket.assigns.project_path, dag)
        items = DAG.list_items(dag)
        {:noreply, assign(socket, dag: dag, items: items)}

      # Remove fan_in marker
      String.starts_with?(id, "fan_in_") ->
        node_id = String.replace_prefix(id, "fan_in_", "")

        edges =
          Enum.map(dag.edges, fn edge ->
            if edge.from == node_id, do: %{edge | fan_in: false}, else: edge
          end)

        dag = %{dag | edges: edges}
        DAG.save(socket.assigns.project_path, dag)
        items = DAG.list_items(dag)
        {:noreply, assign(socket, dag: dag, items: items)}

      # Remove node
      true ->
        nodes = Enum.reject(dag.nodes, &(&1.id == id))
        edges = Enum.reject(dag.edges, &(&1.from == id || &1.to == id))
        dag = %{dag | nodes: nodes, edges: edges}
        DAG.save(socket.assigns.project_path, dag)
        items = DAG.list_items(dag)
        {:noreply, assign(socket, dag: dag, items: items)}
    end
  end

  @impl true
  def handle_event("reorder", %{"ids" => ids}, socket) do
    # ids contains both nodes and fan markers in their new order
    # Fan marker position determines which edge gets the flag:
    # - The node BEFORE a fan marker gets the flag on its outgoing edge

    # Extract node order and track which nodes should have fan_out/fan_in
    {node_ids, fan_outs, fan_ins} = process_reorder_ids(ids)

    edges =
      node_ids
      |> Enum.chunk_every(2, 1, [nil])
      |> Enum.map(fn [from, to] ->
        %DAG.Edge{
          from: from,
          to: to,
          fan_out: from in fan_outs,
          fan_in: from in fan_ins
        }
      end)

    dag = %{socket.assigns.dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_dag_editor)
    {:noreply, socket}
  end

  # Process reorder IDs to extract node order and fan marker assignments
  # Returns {node_ids, fan_out_nodes, fan_in_nodes}
  defp process_reorder_ids(ids) do
    {node_ids, fan_outs, fan_ins, _last_node} =
      Enum.reduce(ids, {[], MapSet.new(), MapSet.new(), nil}, fn id, {nodes, outs, ins, last} ->
        cond do
          String.starts_with?(id, "fan_out_") ->
            # Assign fan_out to the last node we saw
            outs = if last, do: MapSet.put(outs, last), else: outs
            {nodes, outs, ins, last}

          String.starts_with?(id, "fan_in_") ->
            # Assign fan_in to the last node we saw
            ins = if last, do: MapSet.put(ins, last), else: ins
            {nodes, outs, ins, last}

          true ->
            # It's a node
            {nodes ++ [id], outs, ins, id}
        end
      end)

    {node_ids, fan_outs, fan_ins}
  end

  defp add_edge_to_end(dag, new_id) do
    case List.last(dag.edges) do
      nil ->
        %{dag | edges: [%DAG.Edge{from: new_id, to: nil}]}

      last_edge ->
        edges = List.replace_at(dag.edges, -1, %{last_edge | to: new_id})
        edges = edges ++ [%DAG.Edge{from: new_id, to: nil}]
        %{dag | edges: edges}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="dag-editor" class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
      <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-2xl max-h-[80vh] flex flex-col">
        <div class="px-6 py-4 border-b border-gray-700 flex items-center justify-between">
          <h2 class="text-xl font-semibold text-gray-100">Edit Pipeline</h2>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>

        <div class="px-6 py-4 border-b border-gray-700 flex gap-2">
          <button
            phx-click="add_node"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white"
          >
            + Add Node
          </button>
          <button
            phx-click="add_fan_out"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            + Fan Out
          </button>
          <button
            phx-click="add_fan_in"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            + Fan In
          </button>
        </div>

        <div class="flex-1 overflow-y-auto p-4" id="dag-items" phx-hook="Sortable">
          <div :if={@items == []} class="text-gray-400 italic text-center py-8">
            No nodes yet. Add your first node to get started.
          </div>

          <div :for={item <- @items} class="mb-2" data-id={item.id}>
            <%= if item.type == :node do %>
              <div class="flex items-center gap-2 p-3 bg-gray-700 rounded-lg border border-gray-600">
                <span class="drag-handle cursor-move text-gray-500">≡</span>
                <div class="flex-1">
                  <div class="font-medium text-gray-100">{item.node.name}</div>
                  <div class="text-sm text-gray-400">{item.node.description}</div>
                </div>
                <button
                  phx-click="edit_node"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  class="p-2 text-gray-400 hover:text-gray-200"
                >
                  ✎
                </button>
                <button
                  phx-click="delete_item"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  class="p-2 text-gray-400 hover:text-red-400"
                >
                  🗑
                </button>
              </div>
            <% else %>
              <div class="flex items-center gap-2 py-2">
                <div class="flex-1 border-t border-dashed border-gray-600"></div>
                <span class="drag-handle cursor-move text-gray-400 px-1">≡</span>
                <span class={[
                  "px-3 py-1 text-sm rounded",
                  item.type == :fan_out && "bg-green-900 text-green-300",
                  item.type == :fan_in && "bg-purple-900 text-purple-300"
                ]}>
                  {if item.type == :fan_out, do: "⑂ FAN OUT", else: "⑀ FAN IN"}
                </span>
                <button
                  phx-click="delete_item"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  class="p-1 text-gray-500 hover:text-red-400 text-sm"
                  title="Remove fan marker"
                >
                  ✕
                </button>
                <div class="flex-1 border-t border-dashed border-gray-600"></div>
              </div>
            <% end %>
          </div>
        </div>

        <%!-- Node Editor Modal --%>
        <div :if={@editing_node} class="absolute inset-0 bg-gray-900/90 flex items-center justify-center">
          <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-xl p-6">
            <h3 class="text-lg font-semibold text-gray-100 mb-4">
              Edit Node
            </h3>
            <form phx-submit="save_node" phx-target={@myself} class="space-y-4">
              <div>
                <label class="block text-sm font-medium text-gray-300 mb-1">Name</label>
                <input
                  type="text"
                  name="name"
                  value={@editing_node.name}
                  class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
                />
              </div>
              <div>
                <label class="block text-sm font-medium text-gray-300 mb-1">Description</label>
                <input
                  type="text"
                  name="description"
                  value={@editing_node.description}
                  class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
                />
              </div>
              <div>
                <label class="block text-sm font-medium text-gray-300 mb-1">Agent Config</label>
                <select
                  name="agent_config"
                  class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
                >
                  <option value="">None (use defaults)</option>
                  <%= for config <- @available_configs do %>
                    <option value={config.name} selected={@editing_node.agent_config == config.name}>
                      {config.name}
                    </option>
                  <% end %>
                </select>
              </div>
              <div>
                <label class="block text-sm font-medium text-gray-300 mb-1">Prompt</label>
                <textarea
                  name="prompt"
                  rows="4"
                  placeholder="Task instruction for this node..."
                  class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
                >{@editing_node.prompt}</textarea>
              </div>
              <div class="flex justify-end gap-2 pt-2">
                <button
                  type="button"
                  phx-click="cancel_edit"
                  phx-target={@myself}
                  class="px-4 py-2 rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  class="px-4 py-2 rounded bg-blue-600 hover:bg-blue-700 text-white"
                >
                  Save
                </button>
              </div>
            </form>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
