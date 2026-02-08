defmodule Orchestrator.Blackboard.HTTPEndpointTest do
  use ExUnit.Case

  alias Orchestrator.Blackboard

  setup do
    dir = Path.join(System.tmp_dir!(), "http_endpoint_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} =
      Blackboard.start_link(
        project_id: "test-project",
        project_path: dir,
        pubsub: nil
      )

    # Start the HTTP endpoint on a random port
    {:ok, endpoint} =
      Orchestrator.Blackboard.HTTPEndpoint.start_link(port: 0, default_blackboard: bb)

    port = Orchestrator.Blackboard.HTTPEndpoint.port(endpoint)

    on_exit(fn -> File.rm_rf!(dir) end)
    %{port: port, blackboard: bb}
  end

  test "responds to MCP initialize over HTTP", %{port: port} do
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{"protocolVersion" => "2025-03-26"}
      })

    {:ok, resp} = http_post(port, "/mcp", body)
    assert resp.status == 200
    result = resp.body
    assert result["result"]["serverInfo"]["name"] =~ "Blackboard"
  end

  test "responds to tool call over HTTP", %{port: port, blackboard: bb} do
    Blackboard.post(bb, %{
      type: :fact,
      key: "test_key",
      value: "test_value",
      category: :convention,
      source: "human"
    })

    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 2,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_search",
          "arguments" => %{"query" => "test"}
        }
      })

    {:ok, resp} = http_post(port, "/mcp", body)
    assert resp.status == 200
    result = resp.body
    text = hd(result["result"]["content"])["text"]
    entries = Jason.decode!(text)
    assert length(entries) >= 1
  end

  test "returns 404 for unknown paths", %{port: port} do
    {:ok, resp} = http_post(port, "/unknown", "{}")
    assert resp.status == 404
  end

  test "returns 405 for GET on /mcp", %{port: port} do
    url = "http://127.0.0.1:#{port}/mcp"
    {:ok, resp} = Req.get(url)
    assert resp.status == 405
  end

  test "resolves blackboard via project_id query param", %{port: port, blackboard: bb} do
    # Post an entry via the blackboard directly
    Blackboard.post(bb, %{
      type: :fact,
      key: "proj_key",
      value: "proj_value",
      category: :architecture,
      source: "human"
    })

    # The default_blackboard fallback should handle this since the project_id
    # won't match any registered blackboard
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 3,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_search",
          "arguments" => %{"query" => "proj"}
        }
      })

    # With unknown project_id, falls back to default_blackboard
    {:ok, resp} = http_post(port, "/mcp?project_id=unknown-project", body)
    assert resp.status == 200
    result = resp.body
    text = hd(result["result"]["content"])["text"]
    entries = Jason.decode!(text)
    assert length(entries) >= 1
  end

  defp http_post(port, path, body) do
    url = "http://127.0.0.1:#{port}#{path}"

    Req.post(url,
      body: body,
      headers: [{"content-type", "application/json"}, {"accept", "application/json"}]
    )
  end
end
