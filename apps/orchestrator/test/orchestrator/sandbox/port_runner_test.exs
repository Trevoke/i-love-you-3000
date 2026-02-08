defmodule Orchestrator.Sandbox.PortRunnerTest do
  use ExUnit.Case, async: true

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

      # Verify structure: sandbox options, then "claude", then claude options
      # Note: --name has a dynamic timestamp, so we verify it separately
      assert Enum.at(args, 0) == "sandbox"
      assert Enum.at(args, 1) == "run"
      assert Enum.at(args, 2) == "--name"
      assert String.starts_with?(Enum.at(args, 3), "orchestrator-")
      assert Enum.at(args, 4) == "--template"
      assert Enum.at(args, 5) == "orchestrator-agent"
      assert Enum.at(args, 6) == "--credentials"
      assert Enum.at(args, 7) == "host"
      assert Enum.at(args, 8) == "-w"
      assert Enum.at(args, 9) == "/home/user/project"
      # Persistent credential volume mounted at Claude Code's expected path
      assert Enum.at(args, 10) == "-v"
      assert Enum.at(args, 11) == "orchestrator-claude-credentials:/home/agent/.claude"
      assert Enum.at(args, 12) == "claude"
      assert Enum.at(args, 13) == "--input-format"
      assert Enum.at(args, 14) == "stream-json"
      assert Enum.at(args, 15) == "--output-format"
      assert Enum.at(args, 16) == "stream-json"
      assert Enum.at(args, 17) == "--verbose"
      assert Enum.at(args, 18) == "-p"
      assert Enum.at(args, 19) == "Hello world"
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
      # Verify --name is present with dynamic value
      assert "--name" in args
      name_idx = Enum.find_index(args, &(&1 == "--name"))
      assert String.starts_with?(Enum.at(args, name_idx + 1), "orchestrator-")

      # Verify resume flag ordering: --verbose before --resume before -p
      verbose_idx = Enum.find_index(args, &(&1 == "--verbose"))
      resume_idx = Enum.find_index(args, &(&1 == "--resume"))
      prompt_idx = Enum.find_index(args, &(&1 == "-p"))

      assert verbose_idx < resume_idx
      assert resume_idx < prompt_idx
      assert Enum.at(args, resume_idx + 1) == "session-123"
      assert Enum.at(args, prompt_idx + 1) == "Continue"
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

      # Verify --name is present with dynamic value
      assert "--name" in args
      name_idx = Enum.find_index(args, &(&1 == "--name"))
      assert String.starts_with?(Enum.at(args, name_idx + 1), "orchestrator-")

      # Environment variables should be sandbox options (before "claude")
      claude_idx = Enum.find_index(args, &(&1 == "claude"))
      env_idx = Enum.find_index(args, &(&1 == "-e"))

      # Env vars come before "claude"
      assert env_idx < claude_idx

      # Verify env vars are present
      assert "-e" in args
      assert "FOO=bar" in args
      assert "BAZ=qux" in args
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

      # Verify --name is present with dynamic value
      assert "--name" in args
      name_idx = Enum.find_index(args, &(&1 == "--name"))
      assert String.starts_with?(Enum.at(args, name_idx + 1), "orchestrator-")

      # Verify structure: env vars before claude, resume after verbose, prompt last
      claude_idx = Enum.find_index(args, &(&1 == "claude"))
      env_idx = Enum.find_index(args, &(&1 == "-e"))
      resume_idx = Enum.find_index(args, &(&1 == "--resume"))
      prompt_idx = Enum.find_index(args, &(&1 == "-p"))

      # Env vars come before "claude"
      assert env_idx < claude_idx
      # Resume comes after claude
      assert resume_idx > claude_idx
      # Prompt comes last
      assert prompt_idx > resume_idx

      # Verify values
      assert "API_KEY=secret" in args
      assert Enum.at(args, resume_idx + 1) == "abc-123"
      assert Enum.at(args, prompt_idx + 1) == "Continue"
    end

    test "includes append-system-prompt when system_prompt provided" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [],
        env: [],
        system_prompt: "You are a helpful lead agent"
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "--append-system-prompt" in args
      assert "You are a helpful lead agent" in args

      # Verify order: system prompt should be before -p
      system_prompt_idx = Enum.find_index(args, &(&1 == "--append-system-prompt"))
      prompt_idx = Enum.find_index(args, &(&1 == "-p"))
      assert system_prompt_idx < prompt_idx
    end

    test "omits append-system-prompt when system_prompt is nil" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [],
        env: [],
        system_prompt: nil
      }

      {_cmd, args} = PortRunner.build_command(opts)

      refute "--append-system-prompt" in args
    end

    test "includes volume mounts as -v flags" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [{"/host/skills", "/container/.claude/skills"}],
        env: [],
        system_prompt: nil
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "-v" in args
      assert "/host/skills:/container/.claude/skills" in args
    end
  end

  describe "build_command/1 with environment variables" do
    test "includes AGENT_CONTAINER_ID env var" do
      opts = %{
        prompt: "test prompt",
        codebase_path: "/test/path",
        image: nil,
        resume_session: nil,
        volumes: [],
        system_prompt: nil,
        env: [{"AGENT_CONTAINER_ID", "container-abc123"}]
      }

      {_cmd, args} = PortRunner.build_command(opts)

      # Env vars appear as -e KEY=VALUE in sandbox args (before "claude")
      claude_idx = Enum.find_index(args, &(&1 == "claude"))
      sandbox_args = Enum.take(args, claude_idx)

      env_idx = Enum.find_index(sandbox_args, &(&1 == "AGENT_CONTAINER_ID=container-abc123"))
      assert env_idx != nil
      assert Enum.at(sandbox_args, env_idx - 1) == "-e"
    end
  end

  describe "build_command/1 with MCP config" do
    test "includes --mcp-config when mcp_config_path is provided" do
      opts = %{
        prompt: "test prompt",
        codebase_path: "/test/path",
        image: nil,
        resume_session: nil,
        volumes: [],
        system_prompt: nil,
        env: [],
        mcp_config_path: "/tmp/mcp-blackboard.json"
      }

      {_cmd, args} = PortRunner.build_command(opts)

      # MCP config should appear in the claude args section (after "claude")
      claude_idx = Enum.find_index(args, &(&1 == "claude"))
      claude_args = Enum.drop(args, claude_idx + 1)

      assert "--mcp-config" in claude_args
      assert "/tmp/mcp-blackboard.json" in claude_args
    end

    test "omits --mcp-config when not provided" do
      opts = %{
        prompt: "test prompt",
        codebase_path: "/test/path",
        image: nil,
        resume_session: nil,
        volumes: [],
        system_prompt: nil,
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)
      refute "--mcp-config" in args
    end

    test "--mcp-config appears before -p prompt" do
      opts = %{
        prompt: "test prompt",
        codebase_path: "/test/path",
        image: nil,
        resume_session: nil,
        volumes: [],
        system_prompt: nil,
        env: [],
        mcp_config_path: "/tmp/mcp-blackboard.json"
      }

      {_cmd, args} = PortRunner.build_command(opts)

      mcp_idx = Enum.find_index(args, &(&1 == "--mcp-config"))
      prompt_idx = Enum.find_index(args, &(&1 == "-p"))

      assert mcp_idx < prompt_idx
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
