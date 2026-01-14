# Run the Orchestrator TUI
# Usage: mix run run_tui.exs [path]

path = case System.argv() do
  [path | _] -> path
  [] -> nil
end

OrchestratorTui.start(project_path: path)
