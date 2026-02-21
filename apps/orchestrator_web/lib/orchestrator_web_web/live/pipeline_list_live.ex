defmodule OrchestratorWebWeb.PipelineListLive do
  use OrchestratorWebWeb, :live_view

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    {:ok, push_navigate(socket, to: "/projects/#{project_name}/runs")}
  end

  @impl true
  def render(assigns), do: ~H""
end
