defmodule OrchestratorWebWeb.Components.DAGEditor do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWeb.{DAG, Skills}

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:items, [])
     |> assign(:editing_skill, nil)
     |> assign(:skill_content, "")}
  end

  @impl true
  def update(%{project_path: project_path} = assigns, socket) do
    dag = DAG.load(project_path)
    items = DAG.list_items(dag)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:dag, dag)
     |> assign(:items, items)}
  end

  @impl true
  def handle_event("add_skill", _params, socket) do
    # Generate unique skill filename
    id = "skill-#{:rand.uniform(100000)}"
    filename = "#{id}.md"

    skill = %Skills.Skill{
      filename: filename,
      name: "New Skill",
      description: "Description here",
      content: "# New Skill\n\nContent here."
    }

    Skills.save(socket.assigns.project_path, filename, skill)

    node = %DAG.Node{id: id, skill: filename, name: "New Skill", description: "Description here"}
    dag = %{socket.assigns.dag | nodes: socket.assigns.dag.nodes ++ [node]}

    # Add edge from last node to new node
    dag = add_edge_to_end(dag, id)

    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("add_fan_out", _params, socket) do
    dag = socket.assigns.dag

    # Find last edge and mark it as fan_out
    edges = case List.last(dag.edges) do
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
    edges = case List.last(dag.edges) do
      nil -> []
      edge -> List.replace_at(dag.edges, -1, %{edge | fan_in: true})
    end

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("edit_skill", %{"id" => id}, socket) do
    node = Enum.find(socket.assigns.dag.nodes, &(&1.id == id))

    if node do
      skill = Skills.load(socket.assigns.project_path, node.skill)
      content = if skill, do: skill.content, else: ""
      {:noreply, assign(socket, editing_skill: node, skill_content: content)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("update_skill_content", %{"content" => content}, socket) do
    {:noreply, assign(socket, skill_content: content)}
  end

  @impl true
  def handle_event("save_skill", _params, socket) do
    node = socket.assigns.editing_skill

    if node do
      skill = Skills.load(socket.assigns.project_path, node.skill) || %Skills.Skill{}
      skill = %{skill | content: socket.assigns.skill_content, filename: node.skill}
      Skills.save(socket.assigns.project_path, node.skill, skill)
    end

    {:noreply, assign(socket, editing_skill: nil, skill_content: "")}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, editing_skill: nil, skill_content: "")}
  end

  @impl true
  def handle_event("delete_item", %{"id" => id}, socket) do
    dag = socket.assigns.dag

    # Remove node
    nodes = Enum.reject(dag.nodes, &(&1.id == id))

    # Remove edges referencing this node
    edges = Enum.reject(dag.edges, &(&1.from == id || &1.to == id))

    dag = %{dag | nodes: nodes, edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("reorder", %{"ids" => ids}, socket) do
    # Rebuild edges based on new order
    dag = socket.assigns.dag
    skill_ids = Enum.filter(ids, &(!String.starts_with?(&1, "fan_")))

    # Keep fan markers on their original edges
    old_fan_outs = MapSet.new(dag.edges |> Enum.filter(& &1.fan_out) |> Enum.map(& &1.from))
    old_fan_ins = MapSet.new(dag.edges |> Enum.filter(& &1.fan_in) |> Enum.map(& &1.from))

    edges =
      skill_ids
      |> Enum.chunk_every(2, 1, [nil])
      |> Enum.map(fn
        [from, to] ->
          %DAG.Edge{
            from: from,
            to: to,
            fan_out: from in old_fan_outs,
            fan_in: from in old_fan_ins
          }
      end)

    dag = %{dag | edges: edges}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_dag_editor)
    {:noreply, socket}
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
    <div class="fixed inset-0 bg-black/50 flex items-center justify-center z-50">
      <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-2xl max-h-[80vh] flex flex-col">
        <div class="px-6 py-4 border-b border-gray-700 flex items-center justify-between">
          <h2 class="text-xl font-semibold text-gray-100">Edit Pipeline</h2>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>

        <div class="px-6 py-4 border-b border-gray-700 flex gap-2">
          <button
            phx-click="add_skill"
            phx-target={@myself}
            class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white"
          >
            + Add Skill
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
            No skills yet. Add your first skill to get started.
          </div>

          <div :for={item <- @items} class="mb-2" data-id={item.id}>
            <%= if item.type == :skill do %>
              <div class="flex items-center gap-2 p-3 bg-gray-700 rounded-lg border border-gray-600">
                <span class="cursor-move text-gray-500">≡</span>
                <div class="flex-1">
                  <div class="font-medium text-gray-100">{item.node.name}</div>
                  <div class="text-sm text-gray-400">{item.node.description}</div>
                </div>
                <button
                  phx-click="edit_skill"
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
                <span class={[
                  "px-3 py-1 text-sm rounded",
                  item.type == :fan_out && "bg-green-900 text-green-300",
                  item.type == :fan_in && "bg-purple-900 text-purple-300"
                ]}>
                  {if item.type == :fan_out, do: "⑂ FAN OUT", else: "⑀ FAN IN"}
                </span>
                <div class="flex-1 border-t border-dashed border-gray-600"></div>
              </div>
            <% end %>
          </div>
        </div>

        <%!-- Skill Editor Modal --%>
        <div :if={@editing_skill} class="absolute inset-0 bg-gray-900/90 flex items-center justify-center">
          <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-xl p-6">
            <h3 class="text-lg font-semibold text-gray-100 mb-4">
              Edit: {@editing_skill.name}
            </h3>
            <textarea
              phx-change="update_skill_content"
              phx-target={@myself}
              name="content"
              rows="15"
              class="w-full px-4 py-3 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 font-mono text-sm focus:outline-none focus:border-blue-500"
            >{@skill_content}</textarea>
            <div class="flex justify-end gap-2 mt-4">
              <button
                phx-click="cancel_edit"
                phx-target={@myself}
                class="px-4 py-2 rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
              >
                Cancel
              </button>
              <button
                phx-click="save_skill"
                phx-target={@myself}
                class="px-4 py-2 rounded bg-blue-600 hover:bg-blue-700 text-white"
              >
                Save
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
