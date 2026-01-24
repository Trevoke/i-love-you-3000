defmodule OrchestratorWebWeb.ProjectChannel do
  use OrchestratorWebWeb, :channel

  require Logger

  @impl true
  def join("project:" <> project_id, _payload, socket) do
    # Subscribe to sandbox events for this project
    Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "sandbox:#{project_id}")

    socket =
      socket
      |> assign(:project_id, project_id)
      |> assign(:lead_container_id, nil)

    send(self(), :send_initial_state)
    {:ok, socket}
  end

  @impl true
  def handle_info(:send_initial_state, socket) do
    # Get current containers for this project
    containers = Orchestrator.SandboxSupervisor.list_containers(Orchestrator.SandboxSupervisor)

    project_containers =
      containers
      |> Enum.filter(&(&1.project_id == socket.assigns.project_id))

    agents =
      Enum.map(project_containers, fn c ->
        %{
          id: c.id,
          type: to_string(c.type),
          status: to_string(c.status)
        }
      end)

    push(socket, "initial_state", %{beads: [], agents: agents})
    {:noreply, socket}
  end

  @impl true
  def handle_info({:sandbox_output, container_id, output}, socket) do
    push(socket, "agent_output", %{agent_id: container_id, output: output})
    {:noreply, socket}
  end

  @impl true
  def handle_info({:agent_spawned, container}, socket) do
    push(socket, "agent_spawned", %{
      agent_id: container.id,
      type: to_string(container.type)
    })

    {:noreply, socket}
  end

  @impl true
  def handle_info({:agent_stopped, container_id}, socket) do
    push(socket, "agent_stopped", %{agent_id: container_id})
    {:noreply, socket}
  end

  @impl true
  def handle_in("ping", _payload, socket) do
    {:reply, {:ok, %{message: "pong"}}, socket}
  end

  @impl true
  def handle_in("chat_message", %{"message" => message}, socket) do
    project_id = socket.assigns.project_id

    # Spawn or reuse lead agent
    socket =
      case socket.assigns.lead_container_id do
        nil ->
          # Spawn new lead agent
          case spawn_lead_agent(project_id, message) do
            {:ok, container} ->
              Logger.info("Spawned lead agent #{container.id} for project #{project_id}")
              assign(socket, :lead_container_id, container.id)

            {:error, reason} ->
              Logger.error("Failed to spawn lead: #{inspect(reason)}")
              push(socket, "error", %{message: "Failed to spawn agent: #{inspect(reason)}"})
              socket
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
              case spawn_lead_agent(project_id, message) do
                {:ok, container} ->
                  assign(socket, :lead_container_id, container.id)

                {:error, _} ->
                  socket
              end
          end
      end

    {:reply, :ok, socket}
  end

  @impl true
  def handle_in("start_swarm", _payload, socket) do
    project_id = socket.assigns.project_id
    codebase_path = get_codebase_path(project_id)
    beads_path = Path.join(codebase_path, ".beads")

    # Start BeadsWatcher if .beads directory exists
    result =
      if File.dir?(beads_path) do
        case Orchestrator.BeadsWatcher.start_link(
               project_id: project_id,
               beads_dir: beads_path,
               pubsub: OrchestratorWeb.PubSub
             ) do
          {:ok, _pid} ->
            # Start BeadsCoordinator
            Orchestrator.BeadsCoordinator.start_link(
              project_id: project_id,
              codebase_path: codebase_path,
              supervisor: Orchestrator.SandboxSupervisor,
              pubsub: OrchestratorWeb.PubSub
            )

            :ok

          {:error, reason} ->
            Logger.error("Failed to start BeadsWatcher: #{inspect(reason)}")
            {:error, reason}
        end
      else
        Logger.warning("No .beads directory found at #{beads_path}")
        {:error, :no_beads_directory}
      end

    case result do
      :ok ->
        push(socket, "swarm_started", %{})
        {:reply, :ok, socket}

      {:error, reason} ->
        push(socket, "error", %{message: "Failed to start swarm: #{inspect(reason)}"})
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end

  @impl true
  def handle_in("stop_agent", %{"agent_id" => agent_id}, socket) do
    case Orchestrator.SandboxSupervisor.stop_container(Orchestrator.SandboxSupervisor, agent_id) do
      :ok ->
        push(socket, "agent_stopped", %{"agent_id" => agent_id})

        # Clear lead if it was the lead
        socket =
          if socket.assigns.lead_container_id == agent_id do
            assign(socket, :lead_container_id, nil)
          else
            socket
          end

        {:reply, :ok, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end

  @impl true
  def handle_in("spawn_agent", _payload, socket) do
    project_id = socket.assigns.project_id

    case spawn_worker_agent(project_id) do
      {:ok, container} ->
        push(socket, "agent_spawned", %{agent_id: container.id, type: "worker"})
        {:reply, {:ok, %{agent_id: container.id}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end

  # Backwards compatibility
  @impl true
  def handle_in("chat", %{"to" => agent_id, "message" => message}, socket) do
    case Orchestrator.SandboxSupervisor.send_to_lead(
           Orchestrator.SandboxSupervisor,
           agent_id,
           message
         ) do
      :ok ->
        broadcast!(socket, "chat_sent", %{to: agent_id, message: message})

      {:error, _} ->
        :ok
    end

    {:noreply, socket}
  end

  # Private helpers

  defp spawn_lead_agent(project_id, initial_message) do
    Orchestrator.SandboxSupervisor.spawn_lead(
      Orchestrator.SandboxSupervisor,
      project_id: project_id,
      codebase_path: get_codebase_path(project_id),
      initial_message: initial_message,
      agent_config: "lead-default",
      env: []
    )
  end

  defp spawn_worker_agent(project_id) do
    Orchestrator.SandboxSupervisor.spawn_worker(
      Orchestrator.SandboxSupervisor,
      project_id: project_id,
      codebase_path: get_codebase_path(project_id),
      bead_id: "manual-#{System.unique_integer([:positive])}",
      bead_title: "Manual spawn",
      env: []
    )
  end

  defp get_codebase_path(project_id) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{project_id}")
  end
end
