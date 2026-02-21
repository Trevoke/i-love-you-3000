defmodule OrchestratorWebWeb.AgentsLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.{AgentConfig, DAG}
  alias OrchestratorWeb.Skills
  alias OrchestratorWebWeb.Components.ProjectLayout

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    configs = AgentConfig.list(project_path)
    available_skills = Skills.list(project_path) |> Enum.map(& &1.filename)
    agent_usage = compute_agent_usage(project_path)

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:configs, configs)
     |> assign(:available_skills, available_skills)
     |> assign(:agent_usage, agent_usage)
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> assign(:highlighted, nil)}
  end

  defp get_project_path(project_name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{project_name}")
  end

  @impl true
  def handle_params(%{"highlight" => agent_name}, _uri, socket) do
    {:noreply, assign(socket, :highlighted, agent_name)}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp compute_agent_usage(project_path) do
    dag = DAG.load(project_path)

    dag.nodes
    |> Enum.filter(& &1.agent_config)
    |> Enum.group_by(& &1.agent_config)
    |> Map.new(fn {name, nodes} -> {name, Enum.map(nodes, & &1.id)} end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ProjectLayout.project_layout project_name={@project_name} current_tab={:agents}>
      <div class="p-6">
        <div class="max-w-4xl mx-auto">
          <div class="flex justify-between items-center mb-8">
            <h1 class="text-2xl font-bold text-white">Agents</h1>
            <button
              phx-click="new"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg text-white"
            >
              New Agent
            </button>
          </div>

          <%= if @editing do %>
            <.form_panel
              form={@form}
              available_skills={@available_skills}
              editing={@editing}
            />
          <% else %>
            <.configs_list configs={@configs} agent_usage={@agent_usage} highlighted={@highlighted} project_name={@project_name} />
          <% end %>
        </div>
      </div>
    </ProjectLayout.project_layout>
    """
  end

  defp configs_list(assigns) do
    ~H"""
    <div class="space-y-4">
      <%= if @configs == [] do %>
        <p class="text-gray-400 italic">No agent configurations yet. Create one to get started.</p>
      <% else %>
        <%= for config <- @configs do %>
          <div class={["bg-gray-800 rounded-lg p-4", config.name == @highlighted && "ring-2 ring-cyan-400"]}>
            <div class="flex justify-between items-start">
              <div class="flex-1 min-w-0">
                <h3 class="font-semibold text-lg text-white"><%= config.name %></h3>
                <p class="text-gray-400 text-sm">
                  Type: <%= config.type %> |
                  Skills: <%= length(config.skills) %>
                </p>
                <%= if config.system_prompt && config.system_prompt != "" do %>
                  <p class="text-gray-500 text-sm mt-1 truncate" title={config.system_prompt}>
                    <%= String.slice(config.system_prompt, 0, 100) %><%= if String.length(config.system_prompt || "") > 100, do: "..." %>
                  </p>
                <% end %>
                <.usage_indicator name={config.name} agent_usage={@agent_usage} project_name={@project_name} />
              </div>
              <div class="flex gap-2 ml-4 flex-shrink-0">
                <button
                  phx-click="edit"
                  phx-value-name={config.name}
                  class="px-3 py-1 bg-gray-700 hover:bg-gray-600 rounded text-white text-sm"
                >
                  Edit
                </button>
                <button
                  phx-click="duplicate"
                  phx-value-name={config.name}
                  class="px-3 py-1 bg-gray-700 hover:bg-gray-600 rounded text-white text-sm"
                >
                  Duplicate
                </button>
                <button
                  phx-click="delete"
                  phx-value-name={config.name}
                  data-confirm={"Delete #{config.name}?"}
                  class="px-3 py-1 bg-red-600 hover:bg-red-700 rounded text-white text-sm"
                >
                  Delete
                </button>
              </div>
            </div>
          </div>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp usage_indicator(assigns) do
    node_ids = Map.get(assigns.agent_usage, assigns.name, [])
    assigns = assign(assigns, :node_ids, node_ids)

    ~H"""
    <p class="text-sm mt-1">
      <%= if @node_ids == [] do %>
        <span class="text-gray-500 italic">Not used in pipeline</span>
      <% else %>
        <span class="text-cyan-400">
          Used by:
          <%= for {node_id, idx} <- Enum.with_index(@node_ids) do %>
            <a href={"/projects/#{@project_name}/pipeline?select=#{node_id}"}
               class="hover:text-cyan-300 underline"><%= node_id %></a><%= if idx < length(@node_ids) - 1, do: ", " %>
          <% end %>
        </span>
      <% end %>
    </p>
    """
  end

  defp form_panel(assigns) do
    ~H"""
    <div class="bg-gray-800 rounded-lg p-6">
      <h2 class="text-xl font-semibold mb-4 text-white">
        <%= if @editing == :new, do: "New Agent", else: "Edit #{@editing}" %>
      </h2>

      <.form for={@form} phx-submit="save" class="space-y-4">
        <div>
          <label class="block text-sm font-medium mb-1 text-white">Name</label>
          <input
            type="text"
            name="name"
            value={@form["name"]}
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
            placeholder="my-agent"
            required
            disabled={@editing != :new}
          />
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">Type</label>
          <select
            name="type"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
          >
            <option value="lead" selected={@form["type"] == "lead"}>Lead</option>
            <option value="worker" selected={@form["type"] == "worker"}>Worker</option>
            <option value="image_builder" selected={@form["type"] == "image_builder"}>Image Builder</option>
          </select>
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">System Prompt</label>
          <textarea
            name="system_prompt"
            rows="4"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
            placeholder="Custom instructions for this agent..."
          ><%= @form["system_prompt"] %></textarea>
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">Skills</label>
          <div class="space-y-2">
            <%= for skill <- @available_skills do %>
              <label class="flex items-center gap-2 text-white">
                <input
                  type="checkbox"
                  name="skills[]"
                  value={skill}
                  checked={skill in (@form["skills"] || [])}
                  class="rounded bg-gray-700 border-gray-600"
                />
                <span><%= skill %></span>
              </label>
            <% end %>
            <%= if @available_skills == [] do %>
              <p class="text-gray-400 text-sm italic">
                No skills available. Add skills to .ilyk3k/skills/
              </p>
            <% end %>
          </div>
        </div>

        <div>
          <label class="flex items-center gap-2 text-white">
            <input
              type="checkbox"
              name="requires_approval"
              value="true"
              checked={@form["requires_approval"]}
              class="rounded bg-gray-700 border-gray-600"
            />
            <span class="text-sm font-medium">Requires Approval</span>
          </label>
          <p class="text-sm text-gray-400 mt-1 ml-6">
            Pause pipeline at checkpoints for human approval before continuing
          </p>
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">On Failure Prompt</label>
          <textarea
            name="on_failure_prompt"
            rows="3"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
            placeholder="Instructions for the agent if it fails (optional)..."
          ><%= @form["on_failure_prompt"] %></textarea>
          <p class="text-sm text-gray-400 mt-1">
            If set, agent will retry with this prompt instead of failing immediately
          </p>
        </div>

        <div class="flex gap-2 pt-4">
          <button
            type="submit"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg text-white"
          >
            Save
          </button>
          <button
            type="button"
            phx-click="cancel"
            class="px-4 py-2 bg-gray-700 hover:bg-gray-600 rounded-lg text-white"
          >
            Cancel
          </button>
        </div>
      </.form>
    </div>
    """
  end

  @impl true
  def handle_event("new", _params, socket) do
    form = %{
      "name" => "",
      "type" => "lead",
      "system_prompt" => "",
      "skills" => [],
      "requires_approval" => false,
      "on_failure_prompt" => ""
    }

    {:noreply, assign(socket, editing: :new, form: form)}
  end

  @impl true
  def handle_event("edit", %{"name" => name}, socket) do
    case AgentConfig.load(name, socket.assigns.project_path) do
      {:ok, config} ->
        form = %{
          "name" => config.name,
          "type" => Atom.to_string(config.type),
          "system_prompt" => config.system_prompt || "",
          "skills" => config.skills,
          "requires_approval" => config.requires_approval,
          "on_failure_prompt" => config.on_failure_prompt || ""
        }

        {:noreply, assign(socket, editing: name, form: form)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Config not found")}
    end
  end

  @impl true
  def handle_event("duplicate", %{"name" => name}, socket) do
    case AgentConfig.load(name, socket.assigns.project_path) do
      {:ok, config} ->
        form = %{
          "name" => "",
          "type" => Atom.to_string(config.type),
          "system_prompt" => config.system_prompt || "",
          "skills" => config.skills,
          "requires_approval" => config.requires_approval,
          "on_failure_prompt" => config.on_failure_prompt || ""
        }

        {:noreply, assign(socket, editing: :new, form: form)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Config not found")}
    end
  end

  @impl true
  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  @impl true
  def handle_event("save", params, socket) do
    name =
      case socket.assigns.editing do
        :new -> String.trim(params["name"] || "")
        existing_name -> existing_name
      end

    if name == "" do
      {:noreply, put_flash(socket, :error, "Name is required")}
    else
      type =
        case params["type"] do
          "lead" -> :lead
          "worker" -> :worker
          "image_builder" -> :image_builder
          _ -> :lead
        end

      requires_approval = params["requires_approval"] == "true"

      on_failure_prompt =
        case String.trim(params["on_failure_prompt"] || "") do
          "" -> nil
          prompt -> prompt
        end

      config = %AgentConfig{
        name: name,
        type: type,
        system_prompt: params["system_prompt"],
        skills: params["skills"] || [],
        requires_approval: requires_approval,
        on_failure_prompt: on_failure_prompt
      }

      case AgentConfig.save(config, socket.assigns.project_path) do
        :ok ->
          configs = AgentConfig.list(socket.assigns.project_path)
          agent_usage = compute_agent_usage(socket.assigns.project_path)

          {:noreply,
           socket
           |> assign(:configs, configs)
           |> assign(:agent_usage, agent_usage)
           |> assign(:editing, nil)
           |> assign(:form, nil)
           |> put_flash(:info, "Agent config saved")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Failed to save: #{inspect(reason)}")}
      end
    end
  end

  @impl true
  def handle_event("delete", %{"name" => name}, socket) do
    case AgentConfig.delete(name, socket.assigns.project_path) do
      :ok ->
        configs = AgentConfig.list(socket.assigns.project_path)
        agent_usage = compute_agent_usage(socket.assigns.project_path)

        {:noreply,
         socket
         |> assign(:configs, configs)
         |> assign(:agent_usage, agent_usage)
         |> put_flash(:info, "Agent config deleted")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to delete: #{inspect(reason)}")}
    end
  end
end
