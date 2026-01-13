defmodule Orchestrator.Sandbox.PortRunnerTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Sandbox.PortRunner

  describe "build_command/1" do
    test "builds basic command" do
      opts = %{
        prompt: "Hello world",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: nil,
        env: []
      }

      {cmd, args} = PortRunner.build_command(opts)

      assert cmd == "docker"
      assert "sandbox" in args
      assert "run" in args
      assert "claude" in args
      assert "--output-format" in args
      assert "stream-json" in args
      assert "-p" in args
    end

    test "includes resume flag when session provided" do
      opts = %{
        prompt: "Continue",
        codebase_path: "/home/user/project",
        image: nil,
        resume_session: "session-123",
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "--resume" in args
      assert "session-123" in args
    end

    test "includes workspace flag" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/home/user/myproject",
        image: nil,
        resume_session: nil,
        env: []
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "-w" in args
      assert "/home/user/myproject" in args
    end
  end
end
