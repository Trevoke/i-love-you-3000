defmodule OrchestratorTui.WsConnectionTest do
  use ExUnit.Case, async: false

  alias OrchestratorTui.WsConnection

  describe "build_url/1" do
    test "builds websocket URL with defaults" do
      url = WsConnection.build_url(project_id: "my-project")
      assert url == "ws://localhost:4002/socket/websocket?vsn=2.0.0"
    end

    test "builds websocket URL with custom host/port" do
      url = WsConnection.build_url(project_id: "test", host: "example.com", port: 8080)
      assert url == "ws://example.com:8080/socket/websocket?vsn=2.0.0"
    end
  end
end
