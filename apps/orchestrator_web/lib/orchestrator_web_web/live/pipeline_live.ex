defmodule OrchestratorWebWeb.PipelineLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.DAG
  alias Orchestrator.AgentConfig
  alias OrchestratorWebWeb.Components.ProjectLayout

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    dag = DAG.load(project_path)
    items = DAG.list_items(dag)
    configs = AgentConfig.list(project_path)
    available_skills = OrchestratorWeb.Skills.list(project_path) |> Enum.map(& &1.filename)

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:dag, dag)
     |> assign(:items, items)
     |> assign(:available_configs, configs)
     |> assign(:available_skills, available_skills)
     |> assign(:selected_node_id, nil)}
  end

  @impl true
  def handle_params(%{"select" => node_id}, _uri, socket) do
    {:noreply, assign(socket, :selected_node_id, node_id)}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ProjectLayout.project_layout project_name={@project_name} current_tab={:pipeline}>
      <div class="flex-1 flex">
        <%!-- Left panel: DAG structure --%>
        <div class="w-1/2 border-r border-gray-700 flex flex-col">
          <div class="px-4 py-3 border-b border-gray-700 flex gap-2">
            <button
              phx-click="add_node"
              class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white"
            >
              + Add Node
            </button>
            <button
              phx-click="add_fan_out"
              class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
            >
              + Fan Out
            </button>
            <button
              phx-click="add_fan_in"
              class="px-3 py-1.5 text-sm rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
            >
              + Fan In
            </button>
            <button
              :if={@selected_node_id}
              phx-click="delete_item"
              phx-value-id={@selected_node_id}
              class="px-3 py-1.5 text-sm rounded bg-red-600 hover:bg-red-700 text-white ml-auto"
            >
              Delete
            </button>
          </div>
          <div class="flex-1 overflow-y-auto p-4" id="dag-items" phx-hook="Sortable">
            <div :if={@items == []} class="text-gray-400 italic text-center py-8">
              No nodes yet. Add your first node to get started.
            </div>

            <div :for={item <- @items} class="mb-2" data-id={item.id}>
              <%= if item.type == :node do %>
                <div
                  phx-click="select_node"
                  phx-value-id={item.id}
                  class={[
                    "flex items-center gap-2 p-3 rounded-lg border cursor-pointer transition-colors",
                    if(item.id == @selected_node_id,
                      do: "bg-gray-600 border-cyan-400",
                      else: "bg-gray-700 border-gray-600 hover:border-gray-500"
                    )
                  ]}
                >
                  <span class="drag-handle cursor-move text-gray-500">=</span>
                  <div class="flex-1">
                    <div class="font-medium text-gray-100">{item.node.name}</div>
                    <div :if={item.node.agent_config} class="text-sm text-gray-400">
                      {item.node.agent_config}
                    </div>
                  </div>
                </div>
              <% else %>
                <div class="flex items-center gap-2 py-2">
                  <div class="flex-1 border-t border-dashed border-gray-600"></div>
                  <span class="drag-handle cursor-move text-gray-400 px-1">=</span>
                  <span class={[
                    "px-3 py-1 text-sm rounded",
                    item.type == :fan_out && "bg-green-900 text-green-300",
                    item.type == :fan_in && "bg-purple-900 text-purple-300"
                  ]}>
                    {if item.type == :fan_out, do: "FAN OUT", else: "FAN IN"}
                  </span>
                  <button
                    phx-click="delete_item"
                    phx-value-id={item.id}
                    class="p-1 text-gray-500 hover:text-red-400 text-sm"
                  >
                    x
                  </button>
                  <div class="flex-1 border-t border-dashed border-gray-600"></div>
                </div>
              <% end %>
            </div>
          </div>
        </div>

        <%!-- Right panel: Node detail + Agent Config --%>
        <div class="w-1/2 overflow-y-auto">
          <div :if={@selected_node_id == nil} class="p-6 text-center text-gray-500">
            <p class="text-lg">Select a node to edit</p>
            <p class="text-sm mt-2">{length(@dag.nodes)} nodes in pipeline</p>
          </div>
          <% node = selected_node(@dag, @selected_node_id) %>
          <% agent_config = selected_agent_config(@available_configs, node) %>
          <div :if={node} class="p-6 space-y-6">
            <%!-- Node Properties Form --%>
            <form id="node-form" phx-submit="save_node">
              <input type="hidden" name="node_id" value={node.id} />
              <h3 class="text-lg font-semibold text-gray-100 mb-4">Node Properties</h3>
              <div class="space-y-4">
                <div>
                  <label class="block text-sm font-medium text-gray-400 mb-1">Name</label>
                  <input
                    type="text"
                    name="name"
                    value={node.name}
                    class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none"
                  />
                </div>
                <div>
                  <label class="block text-sm font-medium text-gray-400 mb-1">Description</label>
                  <textarea
                    name="description"
                    rows="2"
                    class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none"
                  >{node.description}</textarea>
                </div>
                <div>
                  <label class="block text-sm font-medium text-gray-400 mb-1">Agent Config</label>
                  <select
                    name="agent_config"
                    class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none"
                  >
                    <option value="">None</option>
                    <option
                      :for={config <- @available_configs}
                      value={config.name}
                      selected={config.name == node.agent_config}
                    >
                      {config.name}
                    </option>
                  </select>
                </div>
                <div>
                  <label class="block text-sm font-medium text-gray-400 mb-1">
                    Prompt Override
                  </label>
                  <textarea
                    name="prompt"
                    rows="3"
                    placeholder="Optional node-specific prompt appended to agent's system prompt"
                    class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none placeholder-gray-500"
                  >{node.prompt}</textarea>
                </div>
                <button
                  type="submit"
                  class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded text-sm"
                >
                  Save Node
                </button>
              </div>
            </form>

            <%!-- Agent Config Form --%>
            <div :if={agent_config} class="border-t border-gray-700 pt-6">
              <form id="agent-config-form" phx-submit="save_agent_config">
                <input type="hidden" name="config_name" value={agent_config.name} />
                <h3 class="text-lg font-semibold text-gray-100 mb-1">
                  Agent Config:
                  <a href={"/projects/#{@project_name}/agents?highlight=#{agent_config.name}"}
                     class="text-cyan-400 hover:text-cyan-300">
                    {agent_config.name}
                  </a>
                </h3>
                <% other_nodes = nodes_using_agent(@dag, agent_config.name) -- [node.id] %>
                <p :if={other_nodes != []} class="text-sm text-yellow-400 mb-4">
                  Shared config — also used by: {Enum.join(other_nodes, ", ")}
                </p>
                <div class="space-y-4">
                  <div>
                    <label class="block text-sm font-medium text-gray-400 mb-1">Type</label>
                    <select
                      name="type"
                      class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none"
                    >
                      <option value="lead" selected={agent_config.type == :lead}>lead</option>
                      <option value="worker" selected={agent_config.type == :worker}>worker</option>
                      <option value="image_builder" selected={agent_config.type == :image_builder}>
                        image_builder
                      </option>
                    </select>
                  </div>
                  <div>
                    <label class="block text-sm font-medium text-gray-400 mb-1">System Prompt</label>
                    <textarea
                      name="system_prompt"
                      rows="6"
                      class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none"
                    >{agent_config.system_prompt}</textarea>
                  </div>
                  <div>
                    <label class="block text-sm font-medium text-gray-400 mb-1">Skills</label>
                    <div class="space-y-1">
                      <label
                        :for={skill <- @available_skills}
                        class="flex items-center gap-2 text-gray-300"
                      >
                        <input
                          type="checkbox"
                          name="skills[]"
                          value={skill}
                          checked={skill in agent_config.skills}
                          class="rounded bg-gray-600 border-gray-500"
                        />
                        <span class="text-sm">{skill}</span>
                      </label>
                    </div>
                  </div>
                  <div>
                    <label class="flex items-center gap-2 text-gray-300">
                      <input
                        type="checkbox"
                        name="requires_approval"
                        value="true"
                        checked={agent_config.requires_approval}
                        class="rounded bg-gray-600 border-gray-500"
                      />
                      <span class="text-sm">Requires approval</span>
                    </label>
                  </div>
                  <div>
                    <label class="block text-sm font-medium text-gray-400 mb-1">
                      On Failure Prompt
                    </label>
                    <textarea
                      name="on_failure_prompt"
                      rows="3"
                      placeholder="Optional prompt used when this agent fails"
                      class="w-full bg-gray-700 text-gray-100 rounded px-3 py-2 border border-gray-600 focus:border-cyan-400 focus:outline-none placeholder-gray-500"
                    >{agent_config.on_failure_prompt}</textarea>
                  </div>
                  <button
                    type="submit"
                    class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded text-sm"
                  >
                    Save Agent Config
                  </button>
                </div>
              </form>
            </div>
          </div>
        </div>
      </div>
    </ProjectLayout.project_layout>
    """
  end

  # --- Event handlers ---

  @impl true
  def handle_event("select_node", %{"id" => id}, socket) do
    # Toggle selection if clicking same node
    selected = if socket.assigns.selected_node_id == id, do: nil, else: id
    {:noreply, assign(socket, :selected_node_id, selected)}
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
  def handle_event("delete_item", %{"id" => id}, socket) do
    dag = socket.assigns.dag

    {dag, selected} =
      cond do
        String.starts_with?(id, "fan_out_") ->
          node_id = String.replace_prefix(id, "fan_out_", "")

          edges =
            Enum.map(dag.edges, fn edge ->
              if edge.from == node_id, do: %{edge | fan_out: false}, else: edge
            end)

          {%{dag | edges: edges}, socket.assigns.selected_node_id}

        String.starts_with?(id, "fan_in_") ->
          node_id = String.replace_prefix(id, "fan_in_", "")

          edges =
            Enum.map(dag.edges, fn edge ->
              if edge.from == node_id, do: %{edge | fan_in: false}, else: edge
            end)

          {%{dag | edges: edges}, socket.assigns.selected_node_id}

        true ->
          nodes = Enum.reject(dag.nodes, &(&1.id == id))
          edges = Enum.reject(dag.edges, &(&1.from == id || &1.to == id))
          # Clear selection if deleted node was selected
          selected =
            if socket.assigns.selected_node_id == id,
              do: nil,
              else: socket.assigns.selected_node_id

          {%{dag | nodes: nodes, edges: edges}, selected}
      end

    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items, selected_node_id: selected)}
  end

  @impl true
  def handle_event("reorder", %{"ids" => ids}, socket) do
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
  def handle_event("save_node", params, socket) do
    node_id = params["node_id"]
    dag = socket.assigns.dag

    nodes =
      Enum.map(dag.nodes, fn node ->
        if node.id == node_id do
          agent_config = case params["agent_config"] do
            "" -> nil
            val -> val
          end

          prompt = case params["prompt"] do
            "" -> nil
            val -> val
          end

          %{node |
            name: params["name"],
            description: params["description"],
            agent_config: agent_config,
            prompt: prompt
          }
        else
          node
        end
      end)

    dag = %{dag | nodes: nodes}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply, assign(socket, dag: dag, items: items)}
  end

  @impl true
  def handle_event("save_agent_config", params, socket) do
    config_name = params["config_name"]
    project_path = socket.assigns.project_path

    skills = params["skills"] || []
    requires_approval = params["requires_approval"] == "true"

    on_failure_prompt = case params["on_failure_prompt"] do
      "" -> nil
      val -> val
    end

    type =
      case params["type"] do
        "lead" -> :lead
        "worker" -> :worker
        "image_builder" -> :image_builder
        _ -> :worker
      end

    config = %AgentConfig{
      name: config_name,
      type: type,
      system_prompt: params["system_prompt"],
      skills: skills,
      requires_approval: requires_approval,
      on_failure_prompt: on_failure_prompt
    }

    AgentConfig.save(config, project_path)
    configs = AgentConfig.list(project_path)

    {:noreply, assign(socket, :available_configs, configs)}
  end

  defp process_reorder_ids(ids) do
    {node_ids, fan_outs, fan_ins, _last_node} =
      Enum.reduce(ids, {[], MapSet.new(), MapSet.new(), nil}, fn id, {nodes, outs, ins, last} ->
        cond do
          String.starts_with?(id, "fan_out_") ->
            outs = if last, do: MapSet.put(outs, last), else: outs
            {nodes, outs, ins, last}

          String.starts_with?(id, "fan_in_") ->
            ins = if last, do: MapSet.put(ins, last), else: ins
            {nodes, outs, ins, last}

          true ->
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

  defp selected_node(_dag, nil), do: nil

  defp selected_node(dag, node_id) do
    Enum.find(dag.nodes, &(&1.id == node_id))
  end

  defp selected_agent_config(_configs, nil), do: nil

  defp selected_agent_config(configs, node) do
    if node.agent_config do
      Enum.find(configs, &(&1.name == node.agent_config))
    end
  end

  defp nodes_using_agent(dag, agent_name) do
    dag.nodes
    |> Enum.filter(&(&1.agent_config == agent_name))
    |> Enum.map(& &1.id)
  end
end
