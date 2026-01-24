defmodule Orchestrator.SandboxSupervisorOutputTest do
  use ExUnit.Case, async: true

  alias Orchestrator.SandboxSupervisor

  describe "parse_ndjson_output/1" do
    test "parses valid NDJSON line" do
      input = ~s|{"type":"message","message":{"content":"Hello"}}|
      assert {:ok, %{"type" => "message"}} = SandboxSupervisor.parse_ndjson_output(input)
    end

    test "strips ANSI escape codes before parsing" do
      input = ~s|\e[32m{"type":"init","session_id":"abc"}\e[0m|

      assert {:ok, %{"type" => "init", "session_id" => "abc"}} =
               SandboxSupervisor.parse_ndjson_output(input)
    end

    test "returns error for non-JSON output" do
      input = "Some plain text output"
      assert {:error, _} = SandboxSupervisor.parse_ndjson_output(input)
    end

    test "handles empty string" do
      assert {:error, :empty} = SandboxSupervisor.parse_ndjson_output("")
    end

    test "handles whitespace-only string" do
      assert {:error, :empty} = SandboxSupervisor.parse_ndjson_output("   \n\t  ")
    end
  end
end
