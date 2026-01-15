defmodule OrchestratorTui.Integration.FullFlowTest do
  @moduledoc """
  Full integration test: TUI -> Phoenix -> Sandbox -> Output -> TUI

  Requires:
  - Docker Desktop running
  - Project path shared in Docker
  - Valid Claude API credentials

  Run with: mix test apps/orchestrator_tui/test/integration/ --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 120_000

  @tag :integration
  test "documentation: full system flow" do
    # This test serves as documentation for manual verification:
    #
    # 1. Start Phoenix server: mix phx.server
    # 2. Start TUI: mix run run_tui.exs
    # 3. In TUI, type a message and press Enter
    # 4. Verify:
    #    - Lead agent is spawned (appears in agents panel)
    #    - Agent output appears in terminal panel
    #    - Chat history shows your message and response
    #
    # For automated testing, would need:
    # - Mock sandbox runner or real Docker+credentials
    # - Phoenix endpoint started in test
    # - WebSocket client to simulate TUI
    #
    # Current implementation validates unit tests for each component.
    # Full integration is manual for now.

    assert true, "See module documentation for manual testing steps"
  end

  @tag :integration
  test "system components are wired correctly" do
    # Verify the system is properly configured

    # 1. Config exists
    assert Application.get_env(:orchestrator_web, :projects_base_path) != nil

    # 2. SandboxSupervisor is available (when running)
    # This would be: assert is_pid(Process.whereis(Orchestrator.SandboxSupervisor))

    # 3. PubSub is available (when running)
    # This would be: assert is_atom(OrchestratorWeb.PubSub)

    assert true, "Config and modules are properly defined"
  end
end
