defmodule Orchestrator.Blackboard.MCPRouter do
  @moduledoc """
  Plug router for the Blackboard MCP HTTP endpoint.

  Expects the blackboard GenServer pid to be set in `conn.private[:blackboard_pid]`
  before the request reaches this router. This is typically done by wrapper plug
  middleware in the supervision tree that starts the HTTP listener.

  Handles POST /mcp for JSON-RPC messages and rejects other methods/paths.
  """

  use Plug.Router
  require Logger

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason
  plug :dispatch

  get "/mcp" do
    send_resp(conn, 405, "Method Not Allowed")
  end

  post "/mcp" do
    bb = conn.private[:blackboard_pid]
    params = conn.body_params

    case validate_jsonrpc(params) do
      {:ok, message} ->
        case Orchestrator.Blackboard.MCPServer.handle_message(message, bb) do
          {:ok, nil} ->
            conn
            |> put_resp_content_type("application/json")
            |> send_resp(202, Jason.encode!(%{status: "ok"}))

          {:ok, response} ->
            conn
            |> put_resp_content_type("application/json")
            |> send_resp(200, Jason.encode!(response))

          {:error, error_response} ->
            conn
            |> put_resp_content_type("application/json")
            |> send_resp(200, Jason.encode!(error_response))
        end

      {:error, :invalid_jsonrpc} ->
        error = %{
          jsonrpc: "2.0",
          id: nil,
          error: %{code: -32600, message: "Invalid JSON-RPC message"}
        }

        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(error))
    end
  end

  match _ do
    send_resp(conn, 404, "Not Found")
  end

  defp validate_jsonrpc(%{"jsonrpc" => "2.0"} = msg) do
    cond do
      Map.has_key?(msg, "id") and Map.has_key?(msg, "method") -> {:ok, msg}
      not Map.has_key?(msg, "id") and Map.has_key?(msg, "method") -> {:ok, msg}
      true -> {:error, :invalid_jsonrpc}
    end
  end

  defp validate_jsonrpc(_), do: {:error, :invalid_jsonrpc}
end
