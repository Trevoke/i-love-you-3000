defmodule OrchestratorWebWeb.SkillsLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.AgentConfig
  alias OrchestratorWeb.Skills
  alias OrchestratorWeb.Skills.Skill
  alias OrchestratorWebWeb.Components.ProjectLayout

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)
    skills = Skills.list(project_path)
    configs = AgentConfig.list(project_path)

    skill_usage =
      configs
      |> Enum.flat_map(fn config ->
        Enum.map(config.skills, fn skill -> {skill, config.name} end)
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {:ok,
     socket
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:skills, skills)
     |> assign(:skill_usage, skill_usage)
     |> assign(:expanded, nil)
     |> assign(:editing, nil)
     |> assign(:form, nil)}
  end

  defp get_project_path(project_name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{project_name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ProjectLayout.project_layout project_name={@project_name} current_tab={:skills}>
      <div class="p-6">
        <div class="max-w-4xl mx-auto">
          <div class="flex justify-between items-center mb-8">
            <h1 class="text-2xl font-bold text-white">Skills</h1>
            <button
              phx-click="new"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg text-white"
            >
              Create Skill
            </button>
          </div>

          <%= if @editing do %>
            <.form_panel form={@form} editing={@editing} />
          <% else %>
            <.skills_list skills={@skills} skill_usage={@skill_usage} expanded={@expanded} project_name={@project_name} />
          <% end %>
        </div>
      </div>
    </ProjectLayout.project_layout>
    """
  end

  defp skills_list(assigns) do
    ~H"""
    <div class="space-y-4">
      <%= if @skills == [] do %>
        <p class="text-gray-400 italic">No skills yet. Create one to get started.</p>
      <% else %>
        <%= for skill <- @skills do %>
          <div class="bg-gray-800 rounded-lg p-4">
            <div class="flex justify-between items-start">
              <div
                class="flex-1 min-w-0 cursor-pointer"
                phx-click="toggle_skill"
                phx-value-name={skill.filename}
              >
                <h3 class="font-semibold text-lg text-white"><%= skill.name %></h3>
                <p class="text-gray-400 text-sm"><%= skill.description %></p>
                <.usage_indicator name={skill.filename} skill_usage={@skill_usage} project_name={@project_name} />
              </div>
              <div class="flex gap-2 ml-4 flex-shrink-0">
                <button
                  phx-click="edit"
                  phx-value-name={skill.filename}
                  class="px-3 py-1 bg-gray-700 hover:bg-gray-600 rounded text-white text-sm"
                >
                  Edit
                </button>
                <button
                  phx-click="delete"
                  phx-value-name={skill.filename}
                  data-confirm={"Delete #{skill.name}?"}
                  class="px-3 py-1 bg-red-600 hover:bg-red-700 rounded text-white text-sm"
                >
                  Delete
                </button>
              </div>
            </div>
            <%= if @expanded == skill.filename do %>
              <div class="mt-4 pt-4 border-t border-gray-700">
                <pre class="text-gray-300 text-sm whitespace-pre-wrap"><%= skill.content %></pre>
              </div>
            <% end %>
          </div>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp usage_indicator(assigns) do
    agent_names = Map.get(assigns.skill_usage, assigns.name, [])
    assigns = assign(assigns, :agent_names, agent_names)

    ~H"""
    <p class="text-sm mt-1">
      <%= if @agent_names == [] do %>
        <span class="text-gray-500 italic">Not used by any agent</span>
      <% else %>
        <span class="text-cyan-400">
          Used by:
          <%= for {agent_name, idx} <- Enum.with_index(@agent_names) do %>
            <a href={"/projects/#{@project_name}/agents?highlight=#{agent_name}"}
               class="hover:text-cyan-300 underline"><%= agent_name %></a><%= if idx < length(@agent_names) - 1, do: ", " %>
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
        <%= if @editing == :new, do: "New Skill", else: "Edit #{@editing}" %>
      </h2>

      <.form for={@form} phx-submit="save" class="space-y-4">
        <div>
          <label class="block text-sm font-medium mb-1 text-white">Name</label>
          <input
            type="text"
            name="name"
            value={@form["name"]}
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
            placeholder="my-skill"
            required
            disabled={@editing != :new}
          />
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">Description</label>
          <input
            type="text"
            name="description"
            value={@form["description"]}
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white"
            placeholder="A brief description of what this skill does"
          />
        </div>

        <div>
          <label class="block text-sm font-medium mb-1 text-white">Content</label>
          <textarea
            name="content"
            rows="12"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none text-white font-mono text-sm"
            placeholder="# Skill Instructions&#10;&#10;Detailed instructions for the agent..."
          ><%= @form["content"] %></textarea>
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
  def handle_event("toggle_skill", %{"name" => name}, socket) do
    expanded =
      if socket.assigns.expanded == name do
        nil
      else
        name
      end

    {:noreply, assign(socket, :expanded, expanded)}
  end

  @impl true
  def handle_event("new", _params, socket) do
    form = %{
      "name" => "",
      "description" => "",
      "content" => ""
    }

    {:noreply, assign(socket, editing: :new, form: form)}
  end

  @impl true
  def handle_event("edit", %{"name" => name}, socket) do
    case Skills.load(socket.assigns.project_path, name) do
      %Skill{} = skill ->
        form = %{
          "name" => skill.filename,
          "description" => skill.description,
          "content" => skill.content
        }

        {:noreply, assign(socket, editing: name, form: form)}

      nil ->
        {:noreply, put_flash(socket, :error, "Skill not found")}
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
      skill = %Skill{
        filename: name,
        name: name,
        description: String.trim(params["description"] || ""),
        content: String.trim(params["content"] || "")
      }

      Skills.save(socket.assigns.project_path, name, skill)

      skills = Skills.list(socket.assigns.project_path)
      configs = AgentConfig.list(socket.assigns.project_path)

      skill_usage =
        configs
        |> Enum.flat_map(fn config ->
          Enum.map(config.skills, fn s -> {s, config.name} end)
        end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      {:noreply,
       socket
       |> assign(:skills, skills)
       |> assign(:skill_usage, skill_usage)
       |> assign(:editing, nil)
       |> assign(:form, nil)
       |> put_flash(:info, "Skill saved")}
    end
  end

  @impl true
  def handle_event("delete", %{"name" => name}, socket) do
    Skills.delete(socket.assigns.project_path, name)

    skills = Skills.list(socket.assigns.project_path)
    configs = AgentConfig.list(socket.assigns.project_path)

    skill_usage =
      configs
      |> Enum.flat_map(fn config ->
        Enum.map(config.skills, fn s -> {s, config.name} end)
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {:noreply,
     socket
     |> assign(:skills, skills)
     |> assign(:skill_usage, skill_usage)
     |> put_flash(:info, "Skill deleted")}
  end
end
