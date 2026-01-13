defmodule OrchestratorTui do
  @moduledoc """
  Terminal UI for the Orchestrator.

  Provides a text-based interface for monitoring and interacting with the
  orchestrator system. The TUI displays:

  - Agents panel: List of running agents with their status
  - Beads panel: Task tree showing bead hierarchy and status
  - Detail panel: Detailed view of selected agent or bead

  ## Usage

      # Start the TUI (blocks until quit)
      OrchestratorTui.start()

      # Start with options
      OrchestratorTui.start(websocket_url: "ws://localhost:4000/socket")

  ## Key Bindings

  - `Tab` - Cycle between panels
  - `j`/`k` or Arrow keys - Navigate up/down in lists
  - `Enter` - Select item
  - `q` - Quit

  """

  @doc """
  Starts the TUI application.

  This function blocks the calling process until the user quits the TUI.

  ## Options

  - `:websocket_url` - URL for the Phoenix WebSocket connection (optional)

  ## Examples

      OrchestratorTui.start()
      OrchestratorTui.start(websocket_url: "ws://localhost:4000/socket")

  """
  @spec start(keyword()) :: :ok | {:error, term()}
  def start(opts \\ []) do
    _websocket_url = Keyword.get(opts, :websocket_url)

    # Start the term_ui runtime with our App module
    # The runtime takes over the terminal and blocks until the app exits
    TermUI.Runtime.run(root: OrchestratorTui.App)
  end
end
