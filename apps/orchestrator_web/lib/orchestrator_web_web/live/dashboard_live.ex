defmodule OrchestratorWebWeb.DashboardLive do
  use OrchestratorWebWeb, :live_view

  alias OrchestratorWebWeb.Components.AgentDetailPanel
  alias OrchestratorWebWeb.Components.DAGEditor
  alias OrchestratorWebWeb.Components.ChatPanel
  alias OrchestratorWebWeb.Components.PipelineStarter
  alias OrchestratorWebWeb.Components.PipelineProgress
  alias OrchestratorWebWeb.ActivityFormatter
  alias Orchestrator.Store
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)

    # Verify project exists before seeding
    unless File.dir?(project_path) do
      {:ok,
       socket
       |> put_flash(:error, "Project directory not found: #{project_path}")
       |> redirect(to: "/")}
    else
      # Add to recent projects (also covers direct URI access)
      OrchestratorWeb.RecentProjects.add(project_path)

      # Seed if needed
      unless OrchestratorWeb.Seeder.seeded?(project_path) do
        OrchestratorWeb.Seeder.seed(project_path)
      end

      # Subscribe to project events
      if connected?(socket) do
        Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_name}")
        Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
      end

      # Load persisted containers from store
      persisted_containers = Store.load_containers(project_path)

      # Find the most recent lead container (for potential revival)
      lead_container =
        persisted_containers
        |> Enum.filter(&(&1.type == :lead))
        |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
        |> List.first()

      # Restore active execution graph if any
      graph =
        case GraphPersistence.get_active(project_path) do
          {:ok, g} -> g
          :none -> nil
        end

      {:ok,
       socket
       |> assign(:project_name, project_name)
       |> assign(:project_path, project_path)
       |> assign(:connection_status, :connecting)
       |> assign(:agents, [])
       |> assign(:activity, [])
       |> assign(:chat_open, false)
       |> assign(:dag_editor_open, false)
       |> assign(:pipeline_starter_open, false)
       |> assign(:lead_container_id, nil)
       |> assign(:lead_container, lead_container)
       |> assign(:chat_messages, [])
       |> assign(:graph, graph)
       |> assign(:pipeline_run, graph)
       |> assign(:pipeline_executor, nil)
       |> assign(:pipeline_cost, 0.0)
       |> assign(:node_agents, %{})
       |> assign(:agent_panel_open, false)
       |> assign(:agent_panel_node, nil)
       |> assign(:agent_panel_container, nil)}
    end
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  defp dag_items(project_path) do
    dag = Orchestrator.DAG.load(project_path)
    Orchestrator.DAG.list_items(dag)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <%!-- Header --%>
      <header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">|</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
        <div class="flex items-center gap-4">
          <a
            href={"/projects/#{@project_name}/settings"}
            class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Settings
          </a>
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
      </header>

      <%!-- Main content --%>
      <main class="flex-1 p-6">
        <div class="flex gap-6 h-full">
          <%!-- Pipeline Progress (smaller, left side) --%>
          <div class="w-1/3 flex-shrink-0">
            <.live_component
              module={PipelineProgress}
              id="pipeline-progress"
              graph={@graph}
              run={@pipeline_run}
              items={dag_items(@project_path)}
            />
          </div>

          <%!-- Activity Feed (larger, right side) --%>
          <div class="flex-1">
            <.panel title="" class="h-full">
              <%!-- Header with design doc and cost --%>
              <div class="flex justify-between items-center mb-4 pb-2 border-b border-gray-700">
                <div :if={@pipeline_run && get_design_doc(@pipeline_run)} class="text-gray-100 font-medium">
                  <a href={"#{@project_path}/#{get_design_doc(@pipeline_run)}"} class="hover:text-cyan-400">
                    <%= Path.basename(get_design_doc(@pipeline_run)) %>
                  </a>
                </div>
                <div :if={@pipeline_run == nil} class="text-gray-400">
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
        status={get_node_status(@pipeline_run, @agent_panel_node)}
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
    node_id = Map.get(params, "node")  # May be nil for infra agents

    {:noreply,
     socket
     |> assign(:agent_panel_open, true)
     |> assign(:agent_panel_node, node_id)
     |> assign(:agent_panel_container, container_id)}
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
         |> assign(:pipeline_executor, pid)
         |> assign(:pipeline_run, state.graph)
         |> assign(:graph, state.graph)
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
    # Prepend failure context
    full_message = "[Previous attempt failed. User correction follows.]\n\n#{message}"

    # Resume the agent session
    case Orchestrator.SandboxSupervisor.resume_agent(
           Orchestrator.SandboxSupervisor,
           container_id,
           full_message
         ) do
      :ok ->
        {:noreply, put_flash(socket, :info, "Correction sent to #{node_id}")}
      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to send correction: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:retry_node, node_id}, socket) do
    # Clear output file and restart node
    output_path = Path.join([socket.assigns.project_path, ".i-love-you-3000", "pipeline-outputs", "#{node_id}.json"])
    File.rm(output_path)

    # Tell pipeline executor to restart this node
    if socket.assigns.pipeline_executor do
      send(socket.assigns.pipeline_executor, {:restart_node, node_id})
    end

    {:noreply,
     socket
     |> assign(:agent_panel_open, false)
     |> put_flash(:info, "Retrying #{node_id}...")}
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

    # If chat is open, update status and/or add messages
    if socket.assigns.chat_open do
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

    # Track which node this agent is for (extract from bead_id like "pipeline-run-xxx-write-plan")
    # bead_id format: "pipeline-{run_id}-{node_id}" where run_id is "run-{16 hex chars}"
    # Extract node_id as everything after the run_id pattern
    node_agents =
      case container.current_bead do
        "pipeline-" <> rest ->
          # run_id is "run-{16 hex chars}" - extract node_id after it
          case Regex.run(~r/^run-[a-f0-9]{16}-(.+)$/, rest) do
            [_, node_id] ->
              Map.put(socket.assigns.node_agents, node_id, container.id)

            _ ->
              socket.assigns.node_agents
          end

        _ ->
          socket.assigns.node_agents
      end

    # Extract node_id for pipeline containers
    node_id =
      case container.current_bead do
        "pipeline-" <> rest ->
          case Regex.run(~r/^run-[a-f0-9]{16}-(.+)$/, rest) do
            [_, nid] -> nid
            _ -> nil
          end

        _ ->
          nil
      end

    event = %{
      time: format_time(),
      agent: "system",
      node_id: node_id,
      container_id: container.id,
      message: "Agent spawned: #{container.type}"
    }

    {:noreply,
     socket
     |> assign(:agents, [agent | socket.assigns.agents])
     |> assign(:node_agents, node_agents)
     |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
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

  @impl true
  def handle_info({:pipeline_event, run_id, _event}, socket) do
    case GraphPersistence.load(socket.assigns.project_path, run_id) do
      {:ok, graph} ->
        {:noreply,
         socket
         |> assign(:pipeline_run, graph)
         |> assign(:graph, graph)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:approve_pipeline_checkpoint, socket) do
    if socket.assigns.pipeline_executor do
      Orchestrator.PipelineExecutor.approve_checkpoint(socket.assigns.pipeline_executor)
    end

    {:noreply, socket}
  end

  @impl true
  def handle_info(:stop_pipeline, socket) do
    if socket.assigns.pipeline_executor do
      Orchestrator.PipelineExecutor.abort(socket.assigns.pipeline_executor)
    end

    {:noreply, socket}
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

  # Get design doc from either ExecutionGraph (template_source) or PipelineRun (design_doc)
  defp get_design_doc(%Orchestrator.ExecutionGraph{template_source: source}), do: source
  defp get_design_doc(%{design_doc: doc}), do: doc
  defp get_design_doc(_), do: nil

  defp get_node_status(nil, _node_id), do: nil

  # Handle ExecutionGraph struct
  defp get_node_status(%Orchestrator.ExecutionGraph{nodes: nodes}, node_id) do
    # Find the node by node_type (template node ID)
    case Enum.find(nodes, fn {_exec_id, node} -> node.node_type == node_id end) do
      {_exec_id, node} -> node.status
      nil -> :pending
    end
  end

  # Handle legacy PipelineRun struct (backwards compat)
  defp get_node_status(run, node_id) do
    cond do
      node_id == run.current_node and run.status == :running -> :running
      node_id == run.current_node and run.status == :failed -> :failed
      node_id == run.current_node and run.status == :rebuilding -> :rebuilding
      node_id in run.completed_nodes -> :completed
      true -> :pending
    end
  end
end
