defmodule Orchestrator.Sandbox.PortRunnerTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Sandbox.PortRunner

  describe "build_command/1" do
    test "builds command with correct flag order" do
      opts = %{
        prompt: "Hello world",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: nil,
        env: []
      }

      {cmd, args} = PortRunner.build_command(opts)

      assert cmd == "docker"

      # Verify exact order: sandbox options, then "claude", then claude options
      assert args == [
               "sandbox",
               "run",
               "--template",
               "orchestrator-agent",
               "--credentials",
               "sandbox",
               "-w",
               "/home/user/project",
               "claude",
               "--input-format",
               "stream-json",
               "--output-format",
               "stream-json",
               "--verbose",
               "-p",
               "Hello world"
             ]
    end

    test "includes resume flag after verbose but before prompt" do
      opts = %{
        prompt: "Continue",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: "session-123",
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      # Resume should be part of claude options, after --verbose
      assert args == [
               "sandbox",
               "run",
               "--template",
               "orchestrator-agent",
               "--credentials",
               "sandbox",
               "-w",
               "/home/user/project",
               "claude",
               "--input-format",
               "stream-json",
               "--output-format",
               "stream-json",
               "--verbose",
               "--resume",
               "session-123",
               "-p",
               "Continue"
             ]
    end

    test "includes environment variables as sandbox options before claude" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/home/user/myproject",
        image: nil,
        resume_session: nil,
        env: [{"FOO", "bar"}, {"BAZ", "qux"}]
      }

      {_cmd, args} = PortRunner.build_command(opts)

      # Environment variables should be sandbox options (before "claude")
      assert args == [
               "sandbox",
               "run",
               "--template",
               "orchestrator-agent",
               "--credentials",
               "sandbox",
               "-w",
               "/home/user/myproject",
               "-e",
               "FOO=bar",
               "-e",
               "BAZ=qux",
               "claude",
               "--input-format",
               "stream-json",
               "--output-format",
               "stream-json",
               "--verbose",
               "-p",
               "Hello"
             ]
    end

    test "combines resume session and environment variables correctly" do
      opts = %{
        prompt: "Continue",
        codebase_path: "/workspace",
        image: nil,
        resume_session: "abc-123",
        env: [{"API_KEY", "secret"}]
      }

      {cmd, args} = PortRunner.build_command(opts)

      assert cmd == "docker"

      assert args == [
               "sandbox",
               "run",
               "--template",
               "orchestrator-agent",
               "--credentials",
               "sandbox",
               "-w",
               "/workspace",
               "-e",
               "API_KEY=secret",
               "claude",
               "--input-format",
               "stream-json",
               "--output-format",
               "stream-json",
               "--verbose",
               "--resume",
               "abc-123",
               "-p",
               "Continue"
             ]
    end

    test "includes volume mounts as sandbox options before environment variables" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: nil,
        volumes: [{"/home/user/.claude", "/home/user/.claude"}],
        env: [{"FOO", "bar"}]
      }

      {_cmd, args} = PortRunner.build_command(opts)

      # Volume mounts should come after -w but before -e
      assert args == [
               "sandbox",
               "run",
               "--template",
               "orchestrator-agent",
               "--credentials",
               "sandbox",
               "-w",
               "/home/user/project",
               "-v",
               "/home/user/.claude:/home/user/.claude",
               "-e",
               "FOO=bar",
               "claude",
               "--input-format",
               "stream-json",
               "--output-format",
               "stream-json",
               "--verbose",
               "-p",
               "Hello"
             ]
    end

    test "includes multiple volume mounts" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [
          {"/home/user/.claude", "/home/user/.claude"},
          {"/home/user/.config", "/home/user/.config"}
        ],
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "-v" in args
      assert "/home/user/.claude:/home/user/.claude" in args
      assert "/home/user/.config:/home/user/.config" in args
    end
  end

  describe "format_input_message/2" do
    test "formats user message as stream-json with default session_id" do
      message = "What is the status?"
      json = PortRunner.format_input_message(message)

      decoded = Jason.decode!(json)
      assert decoded["type"] == "user"
      assert decoded["message"]["role"] == "user"
      assert decoded["message"]["content"] == "What is the status?"
      assert decoded["session_id"] == "default"
      assert decoded["parent_tool_use_id"] == nil
    end

    test "uses provided session_id for conversation continuity" do
      message = "Follow up question"
      json = PortRunner.format_input_message(message, "session-abc-123")

      decoded = Jason.decode!(json)
      assert decoded["session_id"] == "session-abc-123"
    end

    test "handles multi-line messages" do
      message = "Line 1\nLine 2\nLine 3"
      json = PortRunner.format_input_message(message)

      decoded = Jason.decode!(json)
      assert decoded["message"]["content"] == "Line 1\nLine 2\nLine 3"
    end
  end
end
