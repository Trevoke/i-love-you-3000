defmodule OrchestratorWebWeb.ActivityFormatter do
  @moduledoc """
  Formats sandbox output messages for display in the activity feed.

  Handles various message types from Claude Code:
  - user: User input messages
  - assistant: Claude responses (text and/or tool use)
  - system: Session lifecycle events
  - result: Completion events with stats
  """

  @max_preview_length 80

  @doc """
  Formats a sandbox output message for the activity feed.
  """
  def format_output(nil), do: "..."
  def format_output(msg) when map_size(msg) == 0, do: "..."

  # User messages - tool results (content blocks with type: "tool_result")
  def format_output(%{"type" => "user", "message" => %{"content" => content}}) when is_list(content) do
    # Check if this is a tool result
    case List.first(content) do
      %{"type" => "tool_result", "content" => result_content} ->
        text = extract_tool_result_text(result_content)
        "Result: #{truncate(text, @max_preview_length)}"

      %{"type" => "text", "text" => _} ->
        text = extract_text_content(content)
        "User: #{truncate(text, @max_preview_length)}"

      _ ->
        text = extract_text_content(content)
        "User: #{truncate(text, @max_preview_length)}"
    end
  end

  def format_output(%{"type" => "user", "message" => %{"content" => content}}) when is_binary(content) do
    "User: #{truncate(content, @max_preview_length)}"
  end

  # User messages - fallback
  def format_output(%{"type" => "user"}) do
    "User: ..."
  end

  # Assistant messages - check for tool use first
  def format_output(%{"type" => "assistant", "message" => %{"content" => content}})
      when is_list(content) do
    tool_uses = Enum.filter(content, &(&1["type"] == "tool_use"))
    text_blocks = Enum.filter(content, &(&1["type"] == "text"))

    cond do
      # Multiple tool uses
      length(tool_uses) > 1 ->
        tool_names = Enum.map(tool_uses, & &1["name"]) |> Enum.join(", ")
        "Tools: #{tool_names}"

      # Single tool use - show with input context
      length(tool_uses) == 1 ->
        tool = hd(tool_uses)
        tool_name = tool["name"] || "tool"
        input_summary = format_tool_input(tool_name, tool["input"] || %{})

        if input_summary != "" do
          "Tool: #{tool_name} (#{input_summary})"
        else
          "Tool: #{tool_name}"
        end

      # Text only
      length(text_blocks) > 0 ->
        text = text_blocks |> Enum.map(& &1["text"]) |> Enum.join(" ") |> String.trim()
        "Assistant: #{truncate(text, @max_preview_length)}"

      true ->
        "Assistant: ..."
    end
  end

  # System messages
  def format_output(%{"type" => "system", "subtype" => "init", "session_id" => session_id}) do
    "Session started (#{String.slice(session_id || "", 0..7)})"
  end

  def format_output(%{"type" => "system", "subtype" => subtype}) when is_binary(subtype) do
    "System: #{subtype}"
  end

  def format_output(%{"type" => "system"}) do
    "System event"
  end

  # Result messages
  def format_output(%{"type" => "result", "subtype" => "success"} = msg) do
    turns = msg["num_turns"]
    cost = msg["total_cost_usd"]

    parts = ["Completed"]
    parts = if turns, do: parts ++ ["#{turns} turns"], else: parts
    parts = if cost && cost > 0, do: parts ++ ["$#{Float.round(cost, 4)}"], else: parts

    Enum.join(parts, " - ")
  end

  def format_output(%{"type" => "result", "subtype" => "error_max_turns"}) do
    "Max turns reached"
  end

  def format_output(%{"type" => "result", "subtype" => "error_during_execution"}) do
    "Error during execution"
  end

  def format_output(%{"type" => "result", "subtype" => subtype}) when is_binary(subtype) do
    "Result: #{subtype}"
  end

  def format_output(%{"type" => "result"}) do
    "Completed"
  end

  # Fallback for other types
  def format_output(%{"type" => type}) when is_binary(type) do
    type
  end

  def format_output(_), do: "..."

  @milestone_tools ["Write", "Edit", "NotebookEdit"]

  @doc """
  Determines if a message is a milestone worth showing in the activity log.

  Milestones: session start, file writes/edits, errors, completion.
  Non-milestones: reads, greps, assistant thinking, user messages.
  """
  @spec is_milestone?(map()) :: boolean()
  def is_milestone?(nil), do: false
  def is_milestone?(msg) when map_size(msg) == 0, do: false

  # System init is a milestone
  def is_milestone?(%{"type" => "system", "subtype" => "init"}), do: true

  # All results are milestones (success, error, etc.)
  def is_milestone?(%{"type" => "result"}), do: true

  # Assistant messages with Write/Edit tools are milestones
  def is_milestone?(%{"type" => "assistant", "message" => %{"content" => content}}) when is_list(content) do
    Enum.any?(content, fn
      %{"type" => "tool_use", "name" => name} -> name in @milestone_tools
      _ -> false
    end)
  end

  # Everything else is not a milestone
  def is_milestone?(_), do: false

  @doc """
  Formats tool input parameters for display context.
  """
  def format_tool_input("Read", %{"file_path" => path}) do
    Path.basename(path)
  end

  def format_tool_input("Write", %{"file_path" => path}) do
    Path.basename(path)
  end

  def format_tool_input("Edit", %{"file_path" => path}) do
    Path.basename(path)
  end

  def format_tool_input("Grep", %{"pattern" => pattern}) do
    truncate(pattern, 30)
  end

  def format_tool_input("Glob", %{"pattern" => pattern}) do
    truncate(pattern, 30)
  end

  def format_tool_input("Bash", %{"command" => cmd}) do
    # Show first part of command
    cmd |> String.split(" ") |> Enum.take(3) |> Enum.join(" ") |> truncate(30)
  end

  def format_tool_input("Task", %{"description" => desc}) do
    truncate(desc, 40)
  end

  def format_tool_input("WebFetch", %{"url" => url}) do
    URI.parse(url).host || truncate(url, 30)
  end

  def format_tool_input("WebSearch", %{"query" => query}) do
    truncate(query, 30)
  end

  def format_tool_input(_tool_name, _input), do: ""

  # Private helpers

  defp extract_text_content(content) when is_binary(content), do: content

  defp extract_text_content(content) when is_list(content) do
    content
    |> Enum.filter(&(&1["type"] == "text"))
    |> Enum.map(& &1["text"])
    |> Enum.join(" ")
    |> String.trim()
  end

  defp extract_text_content(_), do: ""

  # Tool results can be string or list of content blocks
  defp extract_tool_result_text(content) when is_binary(content), do: content

  defp extract_tool_result_text(content) when is_list(content) do
    content
    |> Enum.map(fn
      %{"type" => "text", "text" => text} -> text
      %{"text" => text} -> text
      _ -> ""
    end)
    |> Enum.join(" ")
    |> String.trim()
  end

  defp extract_tool_result_text(_), do: ""

  defp truncate(text, max_length) when is_binary(text) do
    text = String.trim(text)

    if String.length(text) > max_length do
      String.slice(text, 0, max_length) <> "..."
    else
      text
    end
  end

  defp truncate(_, _), do: ""
end
