defmodule OrchestratorWebWeb.ActivityFormattingTest do
  use ExUnit.Case, async: true

  # Test the activity message formatting functions from DashboardLive
  # These are private functions, so we test them via a test helper module

  alias OrchestratorWebWeb.ActivityFormatter

  describe "format_output/1" do
    test "formats user message with content preview" do
      msg = %{
        "type" => "user",
        "message" => %{
          "role" => "user",
          "content" => "Please help me fix this authentication bug in the login system"
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "User:"
      assert result =~ "Please help me fix this authentication bug"
    end

    test "formats user message with list content" do
      msg = %{
        "type" => "user",
        "message" => %{
          "role" => "user",
          "content" => [%{"type" => "text", "text" => "Check this file please"}]
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "User:"
      assert result =~ "Check this file"
    end

    test "formats assistant text message" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "role" => "assistant",
          "content" => [
            %{
              "type" => "text",
              "text" => "I'll help you debug that issue. Let me check the code."
            }
          ]
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Assistant:"
      assert result =~ "I'll help you debug"
    end

    test "formats assistant message with tool use" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "role" => "assistant",
          "content" => [
            %{"type" => "text", "text" => "Let me read that file."},
            %{
              "type" => "tool_use",
              "id" => "toolu_123",
              "name" => "Read",
              "input" => %{"file_path" => "/app/lib/auth.ex"}
            }
          ]
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Tool: Read"
    end

    test "formats assistant message with multiple tool uses" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "role" => "assistant",
          "content" => [
            %{"type" => "tool_use", "name" => "Read"},
            %{"type" => "tool_use", "name" => "Grep"}
          ]
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Tools: Read, Grep"
    end

    test "formats assistant message with tool_use showing input summary for Read" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "role" => "assistant",
          "content" => [
            %{
              "type" => "tool_use",
              "name" => "Read",
              "input" => %{"file_path" => "/very/long/path/to/some/file.ex"}
            }
          ]
        }
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Read"
      assert result =~ "file.ex"
    end

    test "formats system init message" do
      msg = %{
        "type" => "system",
        "subtype" => "init",
        "session_id" => "abc123"
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Session started"
    end

    test "formats system message without subtype" do
      msg = %{"type" => "system"}

      result = ActivityFormatter.format_output(msg)
      assert result == "System event"
    end

    test "formats result success message" do
      msg = %{
        "type" => "result",
        "subtype" => "success",
        "total_cost_usd" => 0.0234,
        "duration_ms" => 15432,
        "num_turns" => 5
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Completed"
      assert result =~ "5 turns"
    end

    test "formats result error message" do
      msg = %{
        "type" => "result",
        "subtype" => "error_max_turns"
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Max turns reached"
    end

    test "formats result error during execution" do
      msg = %{
        "type" => "result",
        "subtype" => "error_during_execution"
      }

      result = ActivityFormatter.format_output(msg)
      assert result =~ "Error"
    end

    test "formats unknown message type gracefully" do
      msg = %{"type" => "unknown_type", "data" => "something"}

      result = ActivityFormatter.format_output(msg)
      assert result == "unknown_type"
    end

    test "handles nil/empty message" do
      assert ActivityFormatter.format_output(nil) == "..."
      assert ActivityFormatter.format_output(%{}) == "..."
    end
  end

  describe "format_tool_input/2" do
    test "formats Read tool with file path" do
      result = ActivityFormatter.format_tool_input("Read", %{"file_path" => "/app/lib/foo.ex"})
      assert result =~ "foo.ex"
    end

    test "formats Grep tool with pattern" do
      result =
        ActivityFormatter.format_tool_input("Grep", %{"pattern" => "defmodule.*Controller"})

      assert result =~ "defmodule.*Controller"
    end

    test "formats Bash tool with command preview" do
      result = ActivityFormatter.format_tool_input("Bash", %{"command" => "mix test --trace"})
      assert result =~ "mix test"
    end

    test "formats Edit tool with file path" do
      result = ActivityFormatter.format_tool_input("Edit", %{"file_path" => "/app/lib/user.ex"})
      assert result =~ "user.ex"
    end

    test "formats Write tool with file path" do
      result =
        ActivityFormatter.format_tool_input("Write", %{"file_path" => "/app/lib/new_module.ex"})

      assert result =~ "new_module.ex"
    end

    test "formats Task tool with description" do
      result =
        ActivityFormatter.format_tool_input("Task", %{
          "description" => "Search for auth code",
          "prompt" => "..."
        })

      assert result =~ "Search for auth code"
    end

    test "returns empty string for unknown tool" do
      result = ActivityFormatter.format_tool_input("UnknownTool", %{"foo" => "bar"})
      assert result == ""
    end
  end

  describe "is_milestone?/1" do
    test "Write tool is a milestone" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "content" => [%{"type" => "tool_use", "name" => "Write", "input" => %{"file_path" => "/app/foo.ex"}}]
        }
      }
      assert ActivityFormatter.is_milestone?(msg) == true
    end

    test "Edit tool is a milestone" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "content" => [%{"type" => "tool_use", "name" => "Edit", "input" => %{"file_path" => "/app/foo.ex"}}]
        }
      }
      assert ActivityFormatter.is_milestone?(msg) == true
    end

    test "Read tool is NOT a milestone" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "content" => [%{"type" => "tool_use", "name" => "Read", "input" => %{"file_path" => "/app/foo.ex"}}]
        }
      }
      assert ActivityFormatter.is_milestone?(msg) == false
    end

    test "Grep tool is NOT a milestone" do
      msg = %{
        "type" => "assistant",
        "message" => %{
          "content" => [%{"type" => "tool_use", "name" => "Grep", "input" => %{"pattern" => "foo"}}]
        }
      }
      assert ActivityFormatter.is_milestone?(msg) == false
    end

    test "system init is a milestone" do
      msg = %{"type" => "system", "subtype" => "init", "session_id" => "abc"}
      assert ActivityFormatter.is_milestone?(msg) == true
    end

    test "result success is a milestone" do
      msg = %{"type" => "result", "subtype" => "success", "num_turns" => 5}
      assert ActivityFormatter.is_milestone?(msg) == true
    end

    test "result error is a milestone" do
      msg = %{"type" => "result", "subtype" => "error_during_execution"}
      assert ActivityFormatter.is_milestone?(msg) == true
    end

    test "assistant text-only is NOT a milestone" do
      msg = %{
        "type" => "assistant",
        "message" => %{"content" => [%{"type" => "text", "text" => "thinking..."}]}
      }
      assert ActivityFormatter.is_milestone?(msg) == false
    end

    test "user message is NOT a milestone" do
      msg = %{"type" => "user", "message" => %{"content" => "hello"}}
      assert ActivityFormatter.is_milestone?(msg) == false
    end
  end
end
