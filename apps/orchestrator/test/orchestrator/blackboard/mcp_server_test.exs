defmodule Orchestrator.Blackboard.MCPServerTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.MCPRouter

  setup do
    dir = Path.join(System.tmp_dir!(), "mcp_server_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} =
      Blackboard.start_link(
        project_id: "test-project",
        project_path: dir,
        pubsub: nil
      )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{blackboard: bb, project_path: dir}
  end

  defp call_mcp(bb, json_rpc) do
    conn =
      conn(:post, "/mcp", Jason.encode!(json_rpc))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> Plug.Conn.put_private(:blackboard_pid, bb)

    MCPRouter.call(conn, MCPRouter.init([]))
  end

  describe "initialize" do
    test "responds with server info and tool list", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2025-03-26"}
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["result"]["protocolVersion"] == "2025-03-26"
      assert body["result"]["serverInfo"]["name"] =~ "Blackboard"

      tools = body["result"]["tools"]
      tool_names = Enum.map(tools, & &1["name"])
      assert "blackboard_search" in tool_names
      assert "blackboard_read" in tool_names
      assert "blackboard_post" in tool_names
      assert "blackboard_update" in tool_names
    end

    test "includes server instructions in response", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2025-03-26"}
        })

      body = Jason.decode!(conn.resp_body)
      instructions = body["result"]["instructions"]

      assert instructions =~ "blackboard"
      assert instructions =~ "blackboard_search"
      assert instructions =~ "AGENT_CONTAINER_ID"
    end

    test "rejects unsupported protocol version", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2024-01-01"}
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["error"]["code"] == -32600
      assert body["error"]["message"] =~ "Unsupported protocol version"
    end
  end

  describe "notifications" do
    test "initialized notification returns 202", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "method" => "notifications/initialized"
        })

      assert conn.status == 202
    end

    test "cancelled notification returns 202", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "method" => "notifications/cancelled"
        })

      assert conn.status == 202
    end
  end

  describe "ping" do
    test "responds with empty result", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 10,
          "method" => "ping"
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["result"] == %{}
      assert body["id"] == 10
    end
  end

  describe "tools/list" do
    test "returns the four blackboard tools", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 2,
          "method" => "tools/list",
          "params" => %{}
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      tools = body["result"]["tools"]
      assert length(tools) == 4
    end
  end

  describe "tools/call blackboard_post" do
    test "creates a fact and returns it", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 3,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_post",
            "arguments" => %{
              "type" => "fact",
              "key" => "language",
              "value" => "Elixir",
              "category" => "architecture",
              "source" => "agent:container-1"
            }
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["type"] == "fact"
      assert result["key"] == "language"
    end

    test "creates a note and returns it", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 3,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_post",
            "arguments" => %{
              "type" => "note",
              "title" => "Architecture Decision",
              "body" => "We decided to use ETS for caching.",
              "tags" => ["architecture", "caching"],
              "source" => "agent:container-1"
            }
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["type"] == "note"
      assert result["title"] == "Architecture Decision"
    end
  end

  describe "tools/call blackboard_search" do
    test "finds entries by keyword", %{blackboard: bb} do
      Blackboard.post(bb, %{
        type: :fact,
        key: "http_client",
        value: "Req",
        category: :dependency,
        source: "human"
      })

      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 4,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_search",
            "arguments" => %{"query" => "http"}
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      results = Jason.decode!(text)
      assert length(results) == 1
      assert hd(results)["key"] == "http_client"
    end

    test "returns empty list when nothing matches", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 4,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_search",
            "arguments" => %{"query" => "nonexistent"}
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      results = Jason.decode!(text)
      assert results == []
    end
  end

  describe "tools/call blackboard_read" do
    test "reads an entry by ID", %{blackboard: bb} do
      {:ok, entry} =
        Blackboard.post(bb, %{
          type: :fact,
          key: "k",
          value: "v",
          category: :convention,
          source: "human"
        })

      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 5,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_read",
            "arguments" => %{
              "entry_id" => entry.id,
              "subscriber_id" => "container-xyz"
            }
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["id"] == entry.id
    end

    test "returns error for unknown entry", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 5,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_read",
            "arguments" => %{"entry_id" => "bb-nonexistent"}
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      content = hd(body["result"]["content"])
      assert content["text"] =~ "not found"
      assert body["result"]["isError"] == true
    end
  end

  describe "tools/call blackboard_update" do
    test "updates an entry", %{blackboard: bb} do
      {:ok, entry} =
        Blackboard.post(bb, %{
          type: :fact,
          key: "k",
          value: "old",
          category: :convention,
          source: "human"
        })

      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 6,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_update",
            "arguments" => %{
              "entry_id" => entry.id,
              "value" => "new",
              "summary" => "Updated the value",
              "source" => "agent:container-1"
            }
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["value"] == "new"
    end

    test "returns error for unknown entry", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 6,
          "method" => "tools/call",
          "params" => %{
            "name" => "blackboard_update",
            "arguments" => %{
              "entry_id" => "bb-nonexistent",
              "value" => "new",
              "summary" => "Updated the value",
              "source" => "agent:container-1"
            }
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      content = hd(body["result"]["content"])
      assert content["text"] =~ "not found"
      assert body["result"]["isError"] == true
    end
  end

  describe "unknown tool" do
    test "returns error for unknown tool name", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 7,
          "method" => "tools/call",
          "params" => %{
            "name" => "nonexistent_tool",
            "arguments" => %{}
          }
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      content = hd(body["result"]["content"])
      assert content["text"] =~ "Unknown tool"
      assert body["result"]["isError"] == true
    end
  end

  describe "unknown method" do
    test "returns method not found error", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "jsonrpc" => "2.0",
          "id" => 8,
          "method" => "foo/bar"
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["error"]["code"] == -32601
      assert body["error"]["message"] =~ "Method not found"
    end
  end

  describe "invalid JSON-RPC" do
    test "rejects messages without jsonrpc field", %{blackboard: bb} do
      conn =
        call_mcp(bb, %{
          "id" => 1,
          "method" => "ping"
        })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["error"]["code"] == -32600
    end
  end

  describe "HTTP method handling" do
    test "GET /mcp returns 405", %{blackboard: bb} do
      conn =
        conn(:get, "/mcp")
        |> Plug.Conn.put_private(:blackboard_pid, bb)

      conn = MCPRouter.call(conn, MCPRouter.init([]))
      assert conn.status == 405
    end

    test "unknown path returns 404", %{blackboard: bb} do
      conn =
        conn(:get, "/unknown")
        |> Plug.Conn.put_private(:blackboard_pid, bb)

      conn = MCPRouter.call(conn, MCPRouter.init([]))
      assert conn.status == 404
    end
  end
end
