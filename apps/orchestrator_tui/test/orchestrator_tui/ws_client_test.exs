defmodule OrchestratorTui.WsClientTest do
  use ExUnit.Case, async: true

  alias OrchestratorTui.WsClient

  describe "build_url/1" do
    test "builds WebSocket URL from options" do
      opts = [host: "localhost", port: 4000, project_id: "my-project"]

      assert "ws://localhost:4000/socket/websocket?project_id=my-project" =
               WsClient.build_url(opts)
    end

    test "uses defaults" do
      opts = [project_id: "test"]
      assert "ws://localhost:4002/socket/websocket?project_id=test" = WsClient.build_url(opts)
    end
  end

  describe "encode_message/3" do
    test "encodes Phoenix channel message" do
      msg = WsClient.encode_message("project:test", "chat", %{message: "hello"})
      decoded = Jason.decode!(msg)

      assert decoded["topic"] == "project:test"
      assert decoded["event"] == "chat"
      assert decoded["payload"]["message"] == "hello"
      assert decoded["ref"] != nil
    end
  end

  describe "encode_join/1" do
    test "encodes join message for a channel" do
      msg = WsClient.encode_join("project:my-project")
      decoded = Jason.decode!(msg)

      assert decoded["topic"] == "project:my-project"
      assert decoded["event"] == "phx_join"
      assert decoded["payload"] == %{}
    end
  end

  describe "decode_message/1" do
    test "decodes Phoenix channel response" do
      raw =
        Jason.encode!(%{
          "topic" => "project:test",
          "event" => "bead_updated",
          "payload" => %{"id" => "bd-1", "status" => "completed"}
        })

      assert {:ok, msg} = WsClient.decode_message(raw)
      assert msg.topic == "project:test"
      assert msg.event == "bead_updated"
      assert msg.payload["id"] == "bd-1"
    end

    test "returns error for invalid JSON" do
      assert {:error, _} = WsClient.decode_message("not valid json")
    end

    test "returns error for missing required fields" do
      raw = Jason.encode!(%{"topic" => "test"})
      assert {:error, :invalid_format} = WsClient.decode_message(raw)
    end
  end
end
