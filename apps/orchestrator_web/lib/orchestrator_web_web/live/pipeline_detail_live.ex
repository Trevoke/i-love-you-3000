defmodule OrchestratorWebWeb.PipelineDetailLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWebWeb.Components.AgentDetailPanel
  alias OrchestratorWebWeb.Components.DAGEditor
  alias OrchestratorWebWeb.Components.ChatPanel
  alias OrchestratorWebWeb.Components.PipelineStarter
  alias OrchestratorWebWeb.Components.PipelineProgress
  alias OrchestratorWebWeb.Components.ProjectLayout
  alias OrchestratorWebWeb.ActivityFormatter
  alias Orchestrator.Store
  alias Orchestrator.WorkTree.Persistence, as: TreePersistence

  @impl true
  def mount(%{"project_name" => project_name, "run_id" => run_id}, _session, socket) do
    project_path = get_project_path(project_name)

    # Subscribe to events immediately
    if connected?(socket) do
      Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_name}")
      Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
      # Trigger async data load
      send(self(), {:load_data, project_path, run_id})
    end

    {:ok,
     socket
     |> assign(:loading, true)
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:run_id, run_id)
     |> assign(:connection_status, :connecting)
     |> assign(:agents, [])
     |> assign(:activity, [])
     |> assign(:chat_open, false)
     |> assign(:dag_editor_open, false)
     |> assign(:pipeline_starter_open, false)
     |> assign(:lead_container_id, nil)
     |> assign(:lead_container, nil)
     |> assign(:chat_messages, [])
     |> assign(:units, %{})
     |> assign(:run_status, :pending)
     |> assign(:design_doc_path, nil)
     |> assign(:commit_sha, nil)
     |> assign(:pipeline_cost, 0.0)
     |> assign(:node_agents, %{})
     |> assign(:agent_panel_open, false)
     |> assign(:agent_panel_node, nil)
     |> assign(:agent_panel_container, nil)
     |> assign(:approval_reason, nil)}
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Loading state --%>
    <div :if={@loading} class="min-h-screen flex items-center justify-center bg-gray-900">
      <div class="animate-spin h-8 w-8 border-4 border-cyan-400 border-t-transparent rounded-full"></div>
    </div>

    <div :if={!@loading} class="min-h-screen flex flex-col">
      <ProjectLayout.project_layout project_name={@project_name} current_tab={:runs}>
        <%!-- Run-specific sub-header --%>
        <div class="px-6 py-3 bg-gray-800/50 border-b border-gray-700 flex items-center justify-between">
          <div class="flex items-center gap-4">
            <a href={"/projects/#{@project_name}/runs"} class="text-gray-400 hover:text-gray-200">
              &larr; Back to runs
            </a>
            <span class="text-gray-500">|</span>
            <span class="text-gray-100">{short_id(@run_id)}</span>
            <span :if={@design_doc_path} class="text-gray-400">
              {Path.basename(@design_doc_path)}
            </span>
            <span :if={@commit_sha} class="text-gray-500 font-mono text-sm">
              {String.slice(@commit_sha, 0, 7)}
            </span>
            <span :if={@agents != []} class="flex items-center gap-1 text-blue-400 text-sm">
              <span class="inline-block w-2 h-2 rounded-full bg-blue-400 animate-pulse"></span>
              {length(@agents)} running
            </span>
          </div>
          <div class="flex items-center gap-4">
            <button
              phx-click="toggle_dag_editor"
              class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
            >
              Edit Pipeline
            </button>
            <button
              phx-click="toggle_pipeline_starter"
              class="px-4 py-2 text-sm rounded-lg bg-green-600 hover:bg-green-700 text-white"
            >
              Start Pipeline
            </button>
            <button
              :if={@lead_container_id != nil or @lead_container != nil}
              phx-click="reset_lead"
              data-confirm="Reset the lead agent? This will stop the current session and clear conversation history."
              class="px-4 py-2 text-sm rounded-lg bg-red-600 hover:bg-red-700 text-white"
            >
              Reset Lead
            </button>
            <button
              phx-click="toggle_chat"
              class="px-4 py-2 text-sm rounded-lg bg-blue-600 hover:bg-blue-700 text-white"
            >
              Chat
            </button>
          </div>
        </div>

        <%!-- Main content --%>
        <main class="flex-1 p-6">
          <div class="flex gap-6 h-full">
            <%!-- Pipeline Progress (smaller, left side) --%>
            <div class="w-1/3 flex-shrink-0">
              <.live_component
                module={PipelineProgress}
                id="pipeline-progress"
                units={@units}
                run_status={@run_status}
              />
            </div>

            <%!-- Activity Feed (larger, right side) --%>
            <div class="flex-1">
              <.panel title="" class="h-full">
                <%!-- Header with design doc and cost --%>
                <div class="flex justify-between items-center mb-4 pb-2 border-b border-gray-700">
                  <div :if={@design_doc_path} class="text-gray-100 font-medium">
                    <a href={"#{@project_path}/#{@design_doc_path}"} class="hover:text-cyan-400">
                      <%= Path.basename(@design_doc_path) %>
                    </a>
                  </div>
                  <div :if={@design_doc_path == nil} class="text-gray-400">
                    Activity
                  </div>
                  <div :if={@pipeline_cost > 0} class="text-green-400 font-mono text-sm">
                    $<%= Float.round(@pipeline_cost, 2) %>
                  </div>
                </div>

                <div :if={@activity == []} class="text-gray-400 italic">
                  No activity yet
                </div>
                <div :if={@activity != []} class="space-y-2 overflow-y-auto" style="max-height: calc(100vh - 250px);">
                  <div
                    :for={event <- @activity}
                    class="text-sm font-mono cursor-pointer hover:bg-gray-700/50 px-2 py-1 rounded"
                    phx-click="open_agent_from_activity"
                    phx-value-node={event.node_id}
                    phx-value-container={event.container_id}
                  >
                    <span class="text-gray-500"><%= event.time %></span>
                    <span class="text-cyan-400">[<%= event.agent %>]</span>
                    <span class={activity_message_class(event.message)}><%= event.message %></span>
                  </div>
                </div>
              </.panel>
            </div>
          </div>
        </main>
      </ProjectLayout.project_layout>

      <%!-- Chat slide-out panel (always mounted, hidden when closed to preserve state) --%>
      <.live_component
        module={ChatPanel}
        id="chat-panel"
        project_name={@project_name}
        lead_container={@lead_container}
        lead_active={@lead_container_id != nil}
        visible={@chat_open}
      />

      <%!-- Agent Detail Panel (for pipeline agents) --%>
      <.live_component
        module={AgentDetailPanel}
        id="agent-detail-panel"
        project_path={@project_path}
        node_id={@agent_panel_node}
        container_id={@agent_panel_container}
        status={get_node_status(assigns, @agent_panel_node)}
        visible={@agent_panel_open}
      />

      <%!-- DAG Editor Modal --%>
      <.live_component
        :if={@dag_editor_open}
        module={DAGEditor}
        id="dag-editor"
        project_path={@project_path}
      />

      <%!-- Pipeline Starter Modal --%>
      <.live_component
        :if={@pipeline_starter_open}
        module={PipelineStarter}
        id="pipeline-starter"
        project_path={@project_path}
      />
    </div>
    """
  end

  @impl true
  def handle_event("toggle_chat", _params, socket) do
    {:noreply, assign(socket, :chat_open, !socket.assigns.chat_open)}
  end

  @impl true
  def handle_event("toggle_dag_editor", _params, socket) do
    {:noreply, assign(socket, :dag_editor_open, !socket.assigns.dag_editor_open)}
  end

  @impl true
  def handle_event("toggle_pipeline_starter", _params, socket) do
    {:noreply, assign(socket, :pipeline_starter_open, !socket.assigns.pipeline_starter_open)}
  end

  @impl true
  def handle_event("open_agent_from_activity", %{"container" => container_id} = params, socket) do
    node_id = Map.get(params, "node")

    {:noreply,
     socket
     |> assign(:agent_panel_open, true)
     |> assign(:agent_panel_node, node_id)
     |> assign(:agent_panel_container, container_id)}
  end

  @impl true
  def handle_event("select_unit", %{"id" => unit_id}, socket) do
    case Map.get(socket.assigns.units, unit_id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Unit not found")}

      unit ->
        if unit.assigned_to do
          {:noreply,
           socket
           |> assign(:agent_panel_open, true)
           |> assign(:agent_panel_node, unit_id)
           |> assign(:agent_panel_container, unit.assigned_to)}
        else
          {:noreply, put_flash(socket, :info, "Unit has not started yet")}
        end
    end
  end

  @impl true
  def handle_event("retry_unit", %{"unit" => unit_id}, socket) do
    run_id = socket.assigns.run_id

    case Orchestrator.Pipelines.retry_work_unit(run_id, unit_id) do
      :ok ->
        case TreePersistence.load(socket.assigns.project_path, run_id) do
          {:ok, units} ->
            {:noreply, assign(socket, :units, units)}

          {:error, _} ->
            {:noreply, socket}
        end

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to retry: #{reason}")}
    end
  end

  @impl true
  def handle_event("reset_lead", _params, socket) do
    project_path = socket.assigns.project_path

    # Stop running container if any
    if socket.assigns.lead_container_id do
      Orchestrator.SandboxSupervisor.stop_container(
        Orchestrator.SandboxSupervisor,
        socket.assigns.lead_container_id
      )
    end

    # Delete persisted container data
    if socket.assigns.lead_container do
      Store.delete_container(project_path, socket.assigns.lead_container.id)
    end

    # Clear state and notify chat panel
    socket =
      socket
      |> assign(:lead_container_id, nil)
      |> assign(:lead_container, nil)

    # Reset chat panel if open
    if socket.assigns.chat_open do
      send_update(ChatPanel, id: "chat-panel", reset: true)
    end

    {:noreply, put_flash(socket, :info, "Lead agent reset successfully")}
  end

  @impl true
  def handle_info({:load_data, project_path, run_id}, socket) do
    project_name = socket.assigns.project_name

    # Verify project exists
    unless File.dir?(project_path) do
      {:noreply,
       socket
       |> put_flash(:error, "Project directory not found: #{project_path}")
       |> redirect(to: "/")}
    else
      # Add to recent projects
      OrchestratorWeb.RecentProjects.add(project_path)

      # Seed if needed
      unless OrchestratorWeb.Seeder.seeded?(project_path) do
        OrchestratorWeb.Seeder.seed(project_path)
      end

      # Load persisted containers from store
      persisted_containers = Store.load_containers(project_path)

      # Find the most recent lead container
      lead_container =
        persisted_containers
        |> Enum.filter(&(&1.type == :lead))
        |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
        |> List.first()

      # Load the specific run
      case TreePersistence.load(project_path, run_id) do
        {:ok, units} ->
          # Load metadata for design doc path and commit sha
          meta = load_run_metadata(project_path, run_id)
          run_status = compute_run_status(units)

          {:noreply,
           socket
           |> assign(:loading, false)
           |> assign(:lead_container, lead_container)
           |> assign(:units, units)
           |> assign(:run_status, run_status)
           |> assign(:design_doc_path, meta[:template_source])
           |> assign(:commit_sha, meta[:commit_sha])
           |> assign(:pipeline_cost, meta[:total_cost_usd] || 0.0)}

        {:error, _} ->
          {:noreply,
           socket
           |> put_flash(:error, "Pipeline run not found: #{run_id}")
           |> redirect(to: "/projects/#{project_name}")}
      end
    end
  end

  @impl true
  def handle_info(:close_dag_editor, socket) do
    {:noreply, assign(socket, :dag_editor_open, false)}
  end

  @impl true
  def handle_info(:close_pipeline_starter, socket) do
    {:noreply, assign(socket, :pipeline_starter_open, false)}
  end

  @impl true
  def handle_info({:start_pipeline, design_doc, max_workers}, socket) do
    case Orchestrator.PipelineExecutor.start_link(
           project_path: socket.assigns.project_path,
           design_doc: design_doc,
           max_workers: max_workers,
           supervisor: Orchestrator.SandboxSupervisor,
           pubsub: OrchestratorWeb.PubSub
         ) do
      {:ok, pid} ->
        state = Orchestrator.PipelineExecutor.get_state(pid)

        {:noreply,
         socket
         |> assign(:pipeline_starter_open, false)
         |> assign(:units, state.units)
         |> assign(:run_status, state.status)
         |> assign(:design_doc_path, state.design_doc)
         |> assign(:pipeline_cost, 0.0)
         |> assign(:activity, [])
         |> put_flash(:info, "Pipeline started: #{Path.basename(design_doc)}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to start pipeline: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:send_chat, message}, socket) do
    project_name = socket.assigns.project_name
    project_path = socket.assigns.project_path

    socket =
      case socket.assigns.lead_container_id do
        nil ->
          # Spawn new lead agent
          case Orchestrator.SandboxSupervisor.spawn_lead(
                 Orchestrator.SandboxSupervisor,
                 project_id: project_name,
                 codebase_path: project_path,
                 initial_message: message,
                 agent_config: "lead-default",
                 env: []
               ) do
            {:ok, container} ->
              assign(socket, :lead_container_id, container.id)

            {:error, _reason} ->
              put_flash(socket, :error, "Failed to spawn lead agent")
          end

        container_id ->
          # Send to existing lead
          case Orchestrator.SandboxSupervisor.send_to_lead(
                 Orchestrator.SandboxSupervisor,
                 container_id,
                 message
               ) do
            :ok ->
              socket

            {:error, :not_found} ->
              # Lead died, spawn new one
              case Orchestrator.SandboxSupervisor.spawn_lead(
                     Orchestrator.SandboxSupervisor,
                     project_id: project_name,
                     codebase_path: project_path,
                     initial_message: message,
                     agent_config: "lead-default",
                     env: []
                   ) do
                {:ok, container} ->
                  assign(socket, :lead_container_id, container.id)

                {:error, _} ->
                  put_flash(socket, :error, "Failed to spawn lead agent")
              end
          end
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info(:close_chat, socket) do
    {:noreply, assign(socket, :chat_open, false)}
  end

  @impl true
  def handle_info(:close_agent_panel, socket) do
    {:noreply, assign(socket, :agent_panel_open, false)}
  end

  @impl true
  def handle_info({:send_correction, node_id, container_id, message}, socket) do
    result =
      case Orchestrator.SandboxSupervisor.get_container(
             Orchestrator.SandboxSupervisor,
             container_id
           ) do
        {:ok, %{status: :running}} ->
          # Running agent — inject message mid-flight
          Orchestrator.SandboxSupervisor.steer_agent(
            Orchestrator.SandboxSupervisor,
            container_id,
            message
          )

        _ ->
          # Stopped/failed agent — resume with correction context
          full_message = "[Previous attempt failed. User correction follows.]\n\n#{message}"

          Orchestrator.SandboxSupervisor.resume_agent(
            Orchestrator.SandboxSupervisor,
            container_id,
            full_message
          )
      end

    socket =
      case result do
        :ok -> put_flash(socket, :info, "Message sent to #{node_id}")
        {:error, reason} -> put_flash(socket, :error, "Failed to send message: #{inspect(reason)}")
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:retry_node, node_id}, socket) do
    run_id = socket.assigns.run_id

    socket =
      case Orchestrator.Pipelines.retry_work_unit(run_id, node_id) do
        :ok ->
          socket
          |> assign(:agent_panel_open, false)
          |> put_flash(:info, "Retrying #{node_id}...")

        {:error, reason} ->
          socket
          |> assign(:agent_panel_open, false)
          |> put_flash(:error, "Failed to retry #{node_id}: #{reason}")
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:revive_lead, session_id}, socket) do
    project_name = socket.assigns.project_name
    project_path = socket.assigns.project_path

    # Spawn lead with resume_session to continue previous conversation
    case Orchestrator.SandboxSupervisor.spawn_lead(
           Orchestrator.SandboxSupervisor,
           project_id: project_name,
           codebase_path: project_path,
           initial_message: "Continue from where we left off.",
           resume_session: session_id,
           agent_config: "lead-default",
           env: []
         ) do
      {:ok, container} ->
        {:noreply, assign(socket, :lead_container_id, container.id)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Failed to revive lead agent")}
    end
  end

  # PubSub handlers
  @impl true
  def handle_info({:sandbox_output, container_id, output}, socket) do
    # Accumulate cost from result messages
    socket =
      case output do
        %{"type" => "result", "total_cost_usd" => cost} when is_number(cost) ->
          assign(socket, :pipeline_cost, socket.assigns.pipeline_cost + cost)

        _ ->
          socket
      end

    # Only add to activity if it's a milestone
    socket =
      if ActivityFormatter.is_milestone?(output) do
        # Look up which node this agent is for
        node_id =
          Enum.find_value(socket.assigns.node_agents, fn {nid, cid} ->
            if cid == container_id, do: nid, else: nil
          end)

        event = %{
          time: format_time(),
          agent: String.slice(container_id, 0..7),
          node_id: node_id,
          container_id: container_id,
          message: ActivityFormatter.format_output(output)
        }

        assign(socket, :activity, [event | socket.assigns.activity] |> Enum.take(100))
      else
        socket
      end

    # If chat is open and this is from the lead agent, update status and/or add messages
    if socket.assigns.chat_open && socket.assigns.lead_container_id == container_id do
      # Update thinking status based on output type
      update_thinking_status(output)

      # If this is an assistant text message, add to chat
      case extract_chat_message(output) do
        {:ok, content} ->
          send_update(ChatPanel, id: "chat-panel", new_message: %{role: :lead, content: content})

        :skip ->
          :ok
      end
    end

    # If agent panel is open and this is from the displayed container, forward the message
    if socket.assigns.agent_panel_open &&
         socket.assigns.agent_panel_container == container_id do
      # Forward thinking status
      update_agent_thinking_status(output)

      case extract_chat_message(output) do
        {:ok, content} ->
          send_update(OrchestratorWebWeb.Components.AgentDetailPanel,
            id: "agent-detail-panel",
            new_message: %{role: :assistant, content: content}
          )

        :skip ->
          :ok
      end
    end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:agent_spawned, container}, socket) do
    agent = %{id: container.id, type: to_string(container.type), status: "running"}

    # The unit_id IS the bead_id directly
    node_id = container.current_bead
    node_agents = Map.put(socket.assigns.node_agents, node_id, container.id)

    event = %{
      time: format_time(),
      agent: "system",
      node_id: node_id,
      container_id: container.id,
      message: "Agent spawned: #{container.type}"
    }

    socket =
      socket
      |> assign(:agents, [agent | socket.assigns.agents])
      |> assign(:node_agents, node_agents)
      |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))

    # Set lead_container_id if this is a lead agent
    socket =
      if container.type == :lead do
        assign(socket, :lead_container_id, container.id)
      else
        socket
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:agent_stopped, container_id}, socket) do
    # Look up which node this agent was for
    node_id =
      Enum.find_value(socket.assigns.node_agents, fn {nid, cid} ->
        if cid == container_id, do: nid, else: nil
      end)

    event = %{
      time: format_time(),
      agent: "system",
      node_id: node_id,
      container_id: container_id,
      message: "Agent stopped: #{String.slice(container_id, 0..7)}"
    }

    # Clear lead_container_id if this was our lead agent
    socket =
      if socket.assigns.lead_container_id == container_id do
        assign(socket, :lead_container_id, nil)
      else
        socket
      end

    {:noreply,
     socket
     |> assign(:agents, Enum.reject(socket.assigns.agents, &(&1.id == container_id)))
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
  end

  # Work tree event handlers
  @impl true
  def handle_info({:pipeline_event, run_id, {:work_unit_started, run_id, _unit_id, _container_id}}, socket) do
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info({:pipeline_event, run_id, {:work_unit_completed, run_id, _unit_id}}, socket) do
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info({:pipeline_event, run_id, {:work_unit_failed, run_id, _unit_id, _error}}, socket) do
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info({:pipeline_event, run_id, {:units_added, run_id, _unit_ids}}, socket) do
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info({:pipeline_event, run_id, {:run_complete, run_id, _stats}}, socket) do
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info({:pipeline_event, run_id, {:requires_approval, _run_id, reason}}, socket)
      when run_id == socket.assigns.run_id do
    {:noreply,
     socket
     |> assign(:run_status, :paused)
     |> assign(:approval_reason, reason)}
  end

  @impl true
  def handle_info({:pipeline_event, run_id, _event}, socket) do
    # Catch-all for other pipeline events - reload units
    reload_units(socket, run_id)
  end

  @impl true
  def handle_info(:approve_pipeline_checkpoint, socket) do
    case Orchestrator.Pipelines.find(socket.assigns.run_id) do
      {:ok, pid} -> Orchestrator.PipelineExecutor.approve_checkpoint(pid)
      :not_running -> :ok
    end

    {:noreply, socket}
  end

  @impl true
  def handle_info(:stop_pipeline, socket) do
    case Orchestrator.Pipelines.stop(socket.assigns.run_id) do
      :ok ->
        {:noreply, put_flash(socket, :info, "Pipeline stopped")}

      {:error, :not_running} ->
        # Executor already dead (possibly crashed). Reload units from disk
        # so UI reflects the final persisted state (terminate/2 marked
        # running units as failed).
        {:noreply, socket} = reload_units(socket, socket.assigns.run_id)
        {:noreply, put_flash(socket, :info, "Pipeline already stopped")}
    end
  end

  @impl true
  def handle_info({:open_agent_panel, node_id}, socket) do
    container_id = get_agent_for_node(socket, node_id)

    {:noreply,
     socket
     |> assign(:agent_panel_open, true)
     |> assign(:agent_panel_node, node_id)
     |> assign(:agent_panel_container, container_id)}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  # Private helpers

  defp reload_units(socket, run_id) do
    case TreePersistence.load(socket.assigns.project_path, run_id) do
      {:ok, units} ->
        {:noreply,
         socket
         |> assign(:units, units)
         |> assign(:run_status, compute_run_status(units))}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  defp compute_run_status(units) do
    stats = Orchestrator.WorkTree.stats(units)

    cond do
      stats.running > 0 -> :running
      stats.failed > 0 -> :failed
      stats.pending > 0 -> :pending
      stats.completed == stats.total -> :completed
      true -> :pending
    end
  end

  defp load_run_metadata(project_path, run_id) do
    path = Path.join([project_path, ".ilyk3k", "runs", run_id, "metadata.json"])

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} ->
            %{
              template_source: data["template_source"],
              commit_sha: data["commit_sha"],
              total_cost_usd: data["total_cost_usd"]
            }

          {:error, _} ->
            %{}
        end

      {:error, _} ->
        %{}
    end
  end

  # Update thinking indicator based on sandbox output
  defp update_thinking_status(%{"type" => "assistant", "message" => %{"content" => content}})
       when is_list(content) do
    # Check for tool use
    tool_use = Enum.find(content, &(&1["type"] == "tool_use"))

    if tool_use do
      tool_name = tool_use["name"] || "tool"
      send_update(ChatPanel, id: "chat-panel", thinking: "Using #{tool_name}...")
    else
      # Has text content - response is coming, clear thinking
      :ok
    end
  end

  defp update_thinking_status(%{"type" => "result"}) do
    # Processing complete - clear thinking
    send_update(ChatPanel, id: "chat-panel", thinking: nil)
  end

  defp update_thinking_status(_output), do: :ok

  # Update thinking indicator for the agent detail panel
  defp update_agent_thinking_status(%{"type" => "assistant", "message" => %{"content" => content}})
       when is_list(content) do
    tool_use = Enum.find(content, &(&1["type"] == "tool_use"))

    if tool_use do
      tool_name = tool_use["name"] || "tool"
      send_update(AgentDetailPanel, id: "agent-detail-panel", thinking: "Using #{tool_name}...")
    else
      :ok
    end
  end

  defp update_agent_thinking_status(%{"type" => "result"}) do
    send_update(AgentDetailPanel, id: "agent-detail-panel", thinking: nil)
  end

  defp update_agent_thinking_status(_output), do: :ok

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp extract_chat_message(%{"type" => "assistant", "message" => msg}) do
    # Extract text from all content blocks, not just the first
    content = msg["content"] || []

    text =
      content
      |> Enum.filter(&(&1["type"] == "text"))
      |> Enum.map(& &1["text"])
      |> Enum.join("")
      |> String.trim()

    # Only send messages with meaningful content (skip empty or very short streaming chunks)
    if String.length(text) > 10 do
      {:ok, text}
    else
      :skip
    end
  end

  defp extract_chat_message(_), do: :skip

  defp activity_message_class(message) do
    cond do
      String.contains?(message, "Error") or String.contains?(message, "error") -> "text-red-400"
      String.starts_with?(message, "Completed") -> "text-green-400"
      true -> "text-gray-300"
    end
  end

  defp get_agent_for_node(socket, node_id) do
    Map.get(socket.assigns.node_agents, node_id)
  end

  defp get_node_status(assigns, node_id) when is_binary(node_id) do
    case Map.get(assigns.units, node_id) do
      %{status: status} -> status
      nil -> :pending
    end
  end

  defp get_node_status(_assigns, _node_id), do: nil

  defp short_id("run-" <> rest), do: "run-#{String.slice(rest, 0, 8)}"
  defp short_id(id), do: id
end
