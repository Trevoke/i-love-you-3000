defmodule OrchestratorWebWeb.AgentChannel do
  use OrchestratorWebWeb, :channel

  @impl true
  def join("agent:" <> agent_id, _payload, socket) do
    {:ok, assign(socket, :agent_id, agent_id)}
  end

  @impl true
  def handle_in("command", %{"cmd" => cmd}, socket) do
    agent_id = socket.assigns[:agent_id]

    case Orchestrator.SandboxSupervisor.send_to_lead(
           Orchestrator.SandboxSupervisor,
           agent_id,
           cmd
         ) do
      :ok ->
        {:reply, {:ok, %{status: "command_sent"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}
    end
  end
end
