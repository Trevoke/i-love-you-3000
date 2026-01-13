defmodule Orchestrator.NdjsonParserTest do
  use ExUnit.Case, async: true

  alias Orchestrator.NdjsonParser

  describe "parse_line/1" do
    test "parses valid JSON line" do
      line = ~s({"type": "assistant", "message": "hello"})
      assert {:ok, %{"type" => "assistant", "message" => "hello"}} = NdjsonParser.parse_line(line)
    end

    test "returns error for invalid JSON" do
      assert {:error, _} = NdjsonParser.parse_line("not json")
    end

    test "handles empty line" do
      assert {:ok, :empty} = NdjsonParser.parse_line("")
      assert {:ok, :empty} = NdjsonParser.parse_line("   ")
    end
  end

  describe "message_type/1" do
    test "extracts type from parsed message" do
      assert :system = NdjsonParser.message_type(%{"type" => "system"})
      assert :assistant = NdjsonParser.message_type(%{"type" => "assistant"})
      assert :user = NdjsonParser.message_type(%{"type" => "user"})
      assert :result = NdjsonParser.message_type(%{"type" => "result"})
      assert :unknown = NdjsonParser.message_type(%{"foo" => "bar"})
    end
  end

  describe "is_completion?/1" do
    test "returns true for result messages" do
      assert NdjsonParser.is_completion?(%{"type" => "result", "subtype" => "success"})
      assert NdjsonParser.is_completion?(%{"type" => "result", "subtype" => "error"})
    end

    test "returns false for non-result messages" do
      refute NdjsonParser.is_completion?(%{"type" => "assistant"})
      refute NdjsonParser.is_completion?(%{"type" => "system"})
    end
  end
end
