defmodule OrchestratorTui.Application do
  @moduledoc """
  OTP Application for the Orchestrator TUI.

  The TUI is not auto-started; it must be started manually via OrchestratorTui.start/0.
  This allows the application to be included as a dependency without immediately
  taking over the terminal.
  """

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      # Connection GenServer for WebSocket communication
      {OrchestratorTui.Connection, app_pid: nil}
    ]

    opts = [strategy: :one_for_one, name: OrchestratorTui.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
