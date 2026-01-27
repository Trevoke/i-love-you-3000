defmodule Orchestrator.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    runner = Application.get_env(:orchestrator, :sandbox_runner, Orchestrator.Sandbox.MockRunner)
    pubsub = Application.get_env(:orchestrator, :pubsub, nil)

    children = [
      {Registry, keys: :unique, name: Orchestrator.ProjectRegistry},
      {Registry, keys: :unique, name: Orchestrator.PipelineRegistry},
      {Orchestrator.SandboxSupervisor,
       name: Orchestrator.SandboxSupervisor, runner: runner, pubsub: pubsub},
      {DynamicSupervisor, name: Orchestrator.ProjectsSupervisor, strategy: :one_for_one}
    ]

    opts = [strategy: :one_for_one, name: Orchestrator.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
