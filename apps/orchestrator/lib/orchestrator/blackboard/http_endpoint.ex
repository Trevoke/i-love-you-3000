defmodule Orchestrator.Blackboard.HTTPEndpoint do
  @moduledoc """
  HTTP listener for the Blackboard MCP server.

  Starts a Bandit HTTP server that routes MCP requests to the appropriate
  per-project Blackboard GenServer. Agents connect here via MCP Streamable HTTP.

  Project resolution order:
  1. `project_id` query parameter
  2. `x-project-id` request header
  3. Falls back to `default_blackboard` (used in tests)
  """

  require Logger

  def start_link(opts) do
    port = Keyword.get(opts, :port, 4003)
    default_blackboard = Keyword.get(opts, :default_blackboard)

    plug_opts = %{
      default_blackboard: default_blackboard
    }

    bandit_opts = [
      plug: {__MODULE__.Plug, plug_opts},
      port: port,
      ip: {127, 0, 0, 1},
      scheme: :http
    ]

    case Bandit.start_link(bandit_opts) do
      {:ok, pid} ->
        Logger.info("Blackboard MCP server listening on http://127.0.0.1:#{port}/mcp")
        {:ok, pid}

      error ->
        error
    end
  end

  @doc "Returns the port the endpoint is listening on. Useful when started with port: 0."
  def port(pid) do
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    port
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  defmodule Plug do
    @moduledoc false
    @behaviour Elixir.Plug

    def init(opts), do: opts

    def call(conn, opts) do
      case resolve_blackboard(conn, opts) do
        nil ->
          conn
          |> Elixir.Plug.Conn.put_resp_content_type("application/json")
          |> Elixir.Plug.Conn.send_resp(404, Jason.encode!(%{error: "project not found"}))

        bb ->
          conn
          |> Elixir.Plug.Conn.put_private(:blackboard_pid, bb)
          |> Orchestrator.Blackboard.MCPRouter.call(Orchestrator.Blackboard.MCPRouter.init([]))
      end
    end

    defp resolve_blackboard(conn, opts) do
      conn = Elixir.Plug.Conn.fetch_query_params(conn)

      project_id =
        conn.query_params["project_id"] ||
          Elixir.Plug.Conn.get_req_header(conn, "x-project-id") |> List.first()

      cond do
        project_id ->
          case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :blackboard}) do
            [{pid, _}] -> pid
            _ -> opts[:default_blackboard]
          end

        true ->
          opts[:default_blackboard]
      end
    end
  end
end
