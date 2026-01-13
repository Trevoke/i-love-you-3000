defmodule OrchestratorWebWeb.UserSocket do
  use Phoenix.Socket

  channel "project:*", OrchestratorWebWeb.ProjectChannel
  channel "agent:*", OrchestratorWebWeb.AgentChannel

  @impl true
  def connect(_params, socket, _connect_info) do
    {:ok, socket}
  end

  @impl true
  def id(_socket), do: nil
end
