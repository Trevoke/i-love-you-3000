defmodule OrchestratorTui do
  @moduledoc """
  Terminal UI for the Orchestrator.

  Provides a text-based interface for monitoring and interacting with the
  orchestrator system. The TUI displays:

  - Agents panel: List of running agents with their status
  - Beads panel: Task tree showing bead hierarchy and status
  - Detail panel: Detailed view of selected agent or bead

  ## Usage

      # Start the TUI with project selector
      OrchestratorTui.start()

      # Start directly with a project path
      OrchestratorTui.start(project_path: "/path/to/project")

  ## Key Bindings

  - `Tab` - Cycle between panels
  - `j`/`k` or Arrow keys - Navigate up/down in lists
  - `Enter` - Select item
  - `c` - Enter chat mode
  - `s` - Start swarm
  - `q` - Quit

  """

  @doc """
  Starts the TUI application.

  This function blocks the calling process until the user quits the TUI.

  ## Options

  - `:project_path` - Path to project (optional, shows selector if not provided)

  ## Examples

      OrchestratorTui.start()
      OrchestratorTui.start(project_path: "/path/to/project")

  """
  @spec start(keyword()) :: :ok | {:error, term()}
  def start(opts \\ []) do
    # Connection is started by the application supervisor
    # The Runtime will register itself with Connection when a project is selected

    # Start the term_ui runtime with our App module
    # Pass options so App.init/1 can check for project_path
    TermUI.Runtime.run(root: OrchestratorTui.App, opts: opts)
  end
end
