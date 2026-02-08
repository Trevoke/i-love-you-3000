defmodule Orchestrator.Blackboard.MCPServer do
  @moduledoc """
  MCP protocol handler for the Blackboard.
  Implements JSON-RPC message routing for MCP Streamable HTTP transport.

  Handles initialize, ping, tools/list, and tools/call methods.
  Tool calls are routed to the Blackboard GenServer.
  """

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.Entry

  @protocol_version "2025-03-26"

  @doc "Returns the list of MCP tool definitions for the blackboard."
  def tools do
    [
      %{
        name: "blackboard_search",
        description: """
        Search the project knowledge base for entries matching a keyword query.
        Returns a list of entry summaries (id, type, key/title, category/tags, snippet).
        Use this to discover what knowledge is available before reading full entries.
        """,
        inputSchema: %{
          type: "object",
          required: ["query"],
          properties: %{
            query: %{
              type: "string",
              description:
                "Keyword to search for in entry keys, titles, tags, bodies, and categories"
            }
          }
        }
      },
      %{
        name: "blackboard_read",
        description: """
        Read the full content of a blackboard entry by ID.
        This subscribes you to updates -- if another agent modifies this entry, you'll receive a notification.
        Use blackboard_search first to find entry IDs.
        """,
        inputSchema: %{
          type: "object",
          required: ["entry_id"],
          properties: %{
            entry_id: %{
              type: "string",
              description: "The ID of the entry to read (e.g. bb-a1b2c3)"
            },
            subscriber_id: %{
              type: "string",
              description: "Your container ID for subscription notifications"
            }
          }
        }
      },
      %{
        name: "blackboard_post",
        description: """
        Create a new knowledge entry on the project blackboard.
        For facts: if a fact with the same key already exists, it will be updated (upsert).
        For notes: always creates a new entry.

        Entry types:
        - fact: A structured key-value pair (e.g. "http_client" = "Req")
        - note: A longer freeform entry with title and body

        Categories for facts: convention, architecture, dependency, tooling, gotcha, decision
        """,
        inputSchema: %{
          type: "object",
          required: ["type", "source"],
          properties: %{
            type: %{type: "string", enum: ["fact", "note"], description: "Entry type"},
            key: %{type: "string", description: "Fact key (required for facts)"},
            value: %{type: "string", description: "Fact value (required for facts)"},
            category: %{type: "string", description: "Fact category (required for facts)"},
            rationale: %{
              type: "string",
              description: "Why this fact is what it is (optional)"
            },
            title: %{type: "string", description: "Note title (required for notes)"},
            body: %{type: "string", description: "Note body in markdown (required for notes)"},
            tags: %{
              type: "array",
              items: %{type: "string"},
              description: "Tags for notes (optional)"
            },
            source: %{
              type: "string",
              description: "Who is creating this entry (e.g. agent:container-id)"
            },
            scope: %{
              type: "string",
              enum: ["project", "run"],
              description: "Entry scope (default: project)"
            }
          }
        }
      },
      %{
        name: "blackboard_update",
        description: """
        Update an existing blackboard entry. Provide the entry ID and the fields to change.
        You must provide a summary of what changed -- this is sent as a notification to other
        agents who have read this entry.
        """,
        inputSchema: %{
          type: "object",
          required: ["entry_id", "summary", "source"],
          properties: %{
            entry_id: %{type: "string", description: "The ID of the entry to update"},
            value: %{type: "string", description: "New value (for facts)"},
            body: %{type: "string", description: "New body (for notes)"},
            tags: %{
              type: "array",
              items: %{type: "string"},
              description: "New tags (for notes)"
            },
            rationale: %{type: "string", description: "New rationale (for facts)"},
            summary: %{
              type: "string",
              description: "Short description of what changed (sent to subscribers)"
            },
            source: %{
              type: "string",
              description: "Who is making this update (e.g. agent:container-id)"
            }
          }
        }
      }
    ]
  end

  @doc """
  Handle a JSON-RPC message and return a response.

  Returns `{:ok, response_map}` for requests that need a response,
  `{:ok, nil}` for notifications, or `{:error, error_map}` for errors.
  """
  def handle_message(%{"method" => "initialize", "id" => id, "params" => params}, _bb) do
    case params["protocolVersion"] do
      v when v >= @protocol_version ->
        {:ok,
         %{
           jsonrpc: "2.0",
           id: id,
           result: %{
             protocolVersion: @protocol_version,
             capabilities: %{tools: %{listChanged: false}},
             serverInfo: %{name: "Blackboard MCP Server", version: "0.1.0"},
             tools: tools()
           }
         }}

      _ ->
        {:error,
         %{
           jsonrpc: "2.0",
           id: id,
           error: %{code: -32600, message: "Unsupported protocol version"}
         }}
    end
  end

  def handle_message(%{"method" => "notifications/initialized"}, _bb), do: {:ok, nil}
  def handle_message(%{"method" => "notifications/cancelled"}, _bb), do: {:ok, nil}

  def handle_message(%{"method" => "ping", "id" => id}, _bb) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{}}}
  end

  def handle_message(%{"method" => "tools/list", "id" => id}, _bb) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{tools: tools()}}}
  end

  def handle_message(%{"method" => "tools/call", "id" => id, "params" => params}, bb) do
    result = call_tool(params["name"], params["arguments"] || %{}, bb)
    result_or_error(id, result)
  end

  def handle_message(%{"id" => id}, _bb) do
    {:error,
     %{jsonrpc: "2.0", id: id, error: %{code: -32601, message: "Method not found"}}}
  end

  # Tool implementations

  defp call_tool("blackboard_search", %{"query" => query}, bb) do
    results = Blackboard.search(bb, query)
    summaries = Enum.map(results, &summarize_entry/1)
    {:ok, Jason.encode!(summaries)}
  end

  defp call_tool("blackboard_read", %{"entry_id" => id} = args, bb) do
    opts = if args["subscriber_id"], do: [subscriber_id: args["subscriber_id"]], else: []

    case Blackboard.read(bb, id, opts) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, :not_found} -> {:error, "Entry not found: #{id}"}
    end
  end

  defp call_tool("blackboard_post", args, bb) do
    attrs = parse_post_attrs(args)

    case Blackboard.post(bb, attrs) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, reason} -> {:error, "Failed to create entry: #{inspect(reason)}"}
    end
  end

  defp call_tool(
         "blackboard_update",
         %{"entry_id" => id, "summary" => summary, "source" => source} = args,
         bb
       ) do
    changes =
      args
      |> Map.take(["value", "body", "tags", "rationale"])
      |> Enum.map(fn {k, v} -> {String.to_existing_atom(k), v} end)
      |> Map.new()

    case Blackboard.update(bb, id, changes, summary, source) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, :not_found} -> {:error, "Entry not found: #{id}"}
    end
  end

  defp call_tool(name, _args, _bb) do
    {:error, "Unknown tool: #{name}"}
  end

  # Defining these atoms at module level ensures they exist in the atom table
  # for String.to_existing_atom/1 in parse_category/1.
  @valid_categories ~w(convention architecture dependency tooling gotcha decision)a

  defp parse_post_attrs(%{"type" => "fact"} = args) do
    category = parse_category(args["category"])

    %{
      type: :fact,
      key: args["key"],
      value: args["value"],
      category: category,
      rationale: args["rationale"],
      source: args["source"],
      scope: if(args["scope"] == "run", do: :run, else: :project)
    }
  end

  defp parse_post_attrs(%{"type" => "note"} = args) do
    %{
      type: :note,
      title: args["title"],
      body: args["body"],
      tags: args["tags"] || [],
      source: args["source"],
      scope: if(args["scope"] == "run", do: :run, else: :project)
    }
  end

  defp parse_category(category_string) when is_binary(category_string) do
    atom = String.to_existing_atom(category_string)

    unless atom in @valid_categories do
      raise ArgumentError, "invalid category: #{category_string}"
    end

    atom
  end

  defp summarize_entry(%Entry{type: :fact} = e) do
    %{id: e.id, type: "fact", key: e.key, category: Atom.to_string(e.category), snippet: e.value}
  end

  defp summarize_entry(%Entry{type: :note} = e) do
    snippet =
      if e.body && String.length(e.body) > 100,
        do: String.slice(e.body, 0, 100) <> "...",
        else: e.body

    %{id: e.id, type: "note", title: e.title, tags: e.tags, snippet: snippet}
  end

  defp result_or_error(id, {:ok, text}) when is_binary(text) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{content: [%{type: "text", text: text}]}}}
  end

  defp result_or_error(id, {:error, message}) when is_binary(message) do
    {:ok,
     %{
       jsonrpc: "2.0",
       id: id,
       result: %{content: [%{type: "text", text: message}], isError: true}
     }}
  end
end
