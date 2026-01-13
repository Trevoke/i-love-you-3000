defmodule Orchestrator.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Registry, keys: :unique, name: Orchestrator.ProjectRegistry},
      {Orchestrator.ContainerMgr, name: Orchestrator.ContainerMgr},
      {DynamicSupervisor, name: Orchestrator.ProjectsSupervisor, strategy: :one_for_one}
    ]

    opts = [strategy: :one_for_one, name: Orchestrator.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
