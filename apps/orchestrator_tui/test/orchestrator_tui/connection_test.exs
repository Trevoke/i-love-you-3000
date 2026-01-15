defmodule OrchestratorTui.ConnectionTest do
  use ExUnit.Case, async: false

  alias OrchestratorTui.Connection

  describe "init" do
    test "starts with disconnected state" do
      # Connection is started by the application supervisor, so check existing instance
      state = :sys.get_state(Connection)
      assert state.connected == false
    end
  end
end
