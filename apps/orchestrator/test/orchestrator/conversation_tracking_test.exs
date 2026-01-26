defmodule Orchestrator.ConversationTrackingTest do
  @moduledoc """
  Tests for conversation history tracking in SandboxSupervisor.
  """
  use ExUnit.Case, async: false

  # These tests require Docker as SandboxSupervisor.start_link triggers image building
  @moduletag :docker

  alias Orchestrator.SandboxSupervisor
  alias Orchestrator.Sandbox.MockRunner

  @test_project_path "/tmp/conversation_test_#{System.unique_integer([:positive])}"

  setup do
    File.mkdir_p!(@test_project_path)

    {:ok, pid} =
      SandboxSupervisor.start_link(
        name: :conversation_test_sup,
        runner: MockRunner
      )

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
      File.rm_rf!(@test_project_path)
    end)

    %{supervisor: pid}
  end

  describe "user message tracking" do
    test "spawn_lead records initial message on container", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Hello"
        )

      # Container should have the initial message recorded
      {:ok, spawned} = SandboxSupervisor.get_container(sup, container.id)
      assert length(spawned.messages) == 1
      [msg] = spawned.messages
      assert msg.role == :user
      assert msg.content == "Hello"
    end

    test "send_to_lead adds to existing messages", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Hello"
        )

      # Send a follow-up message
      :ok = SandboxSupervisor.send_to_lead(sup, container.id, "What's the weather?")

      {:ok, after_send} = SandboxSupervisor.get_container(sup, container.id)

      # Should have initial + follow-up
      assert length(after_send.messages) == 2
      assert Enum.map(after_send.messages, & &1.content) == ["Hello", "What's the weather?"]
    end

    test "multiple messages are tracked in order", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Start"
        )

      :ok = SandboxSupervisor.send_to_lead(sup, container.id, "First message")
      :ok = SandboxSupervisor.send_to_lead(sup, container.id, "Second message")
      :ok = SandboxSupervisor.send_to_lead(sup, container.id, "Third message")

      {:ok, updated} = SandboxSupervisor.get_container(sup, container.id)

      # Initial + 3 follow-ups = 4 messages
      assert length(updated.messages) == 4

      assert Enum.map(updated.messages, & &1.content) == [
               "Start",
               "First message",
               "Second message",
               "Third message"
             ]
    end
  end

  describe "session_id tracking" do
    test "session_id is captured from init message via PTY callback", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Hello"
        )

      # Simulate PTY sending init message (what PortRunner would do)
      init_json =
        Jason.encode!(%{
          "type" => "system",
          "subtype" => "init",
          "session_id" => "test-session-123"
        })

      # Find the ref for this container by looking at internal state
      # sandbox_refs is %{container_id => ref}
      state = :sys.get_state(sup)
      ref = Map.get(state.sandbox_refs, container.id)

      # Simulate PTY data callback
      send(sup, {:pty_data, ref, init_json <> "\n"})

      # Give it a moment to process
      Process.sleep(10)

      {:ok, updated} = SandboxSupervisor.get_container(sup, container.id)
      IO.puts("Session ID after PTY init: #{inspect(updated.session_id)}")

      assert updated.session_id == "test-session-123"
    end
  end

  describe "assistant message tracking" do
    test "assistant messages are captured from PTY output", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Hello"
        )

      # Get the ref
      state = :sys.get_state(sup)
      ref = Map.get(state.sandbox_refs, container.id)

      # Simulate assistant response via PTY
      assistant_json =
        Jason.encode!(%{
          "type" => "assistant",
          "message" => %{
            "content" => [
              %{
                "type" => "text",
                "text" =>
                  "This is a helpful response with enough content to pass the 10 char threshold."
              }
            ]
          }
        })

      send(sup, {:pty_data, ref, assistant_json <> "\n"})
      Process.sleep(10)

      {:ok, updated} = SandboxSupervisor.get_container(sup, container.id)
      IO.puts("Messages after PTY assistant: #{inspect(updated.messages)}")

      # Should have captured the assistant message
      assistant_msgs = Enum.filter(updated.messages, &(&1.role == :assistant))
      assert length(assistant_msgs) == 1
      assert hd(assistant_msgs).content =~ "helpful response"
    end
  end

  describe "full conversation flow" do
    test "tracks user input and assistant response together", %{supervisor: sup} do
      {:ok, container} =
        SandboxSupervisor.spawn_lead(
          sup,
          project_id: "test-project",
          codebase_path: @test_project_path,
          initial_message: "Hello"
        )

      # Simulate init message to get session_id
      state = :sys.get_state(sup)
      ref = Map.get(state.sandbox_refs, container.id)

      init_json =
        Jason.encode!(%{
          "type" => "system",
          "subtype" => "init",
          "session_id" => "conv-test-session"
        })

      send(sup, {:pty_data, ref, init_json <> "\n"})
      Process.sleep(10)

      # User sends a message - this spawns a new sandbox with --resume
      :ok = SandboxSupervisor.send_to_lead(sup, container.id, "How do I write tests?")

      # Get the NEW ref after send_to_lead (it spawns a new sandbox)
      state = :sys.get_state(sup)
      new_ref = Map.get(state.sandbox_refs, container.id)

      # Simulate assistant response on the new sandbox
      assistant_json =
        Jason.encode!(%{
          "type" => "assistant",
          "message" => %{
            "content" => [
              %{"type" => "text", "text" => "Here's how to write tests in Elixir using ExUnit..."}
            ]
          }
        })

      send(sup, {:pty_data, new_ref, assistant_json <> "\n"})
      Process.sleep(10)

      {:ok, updated} = SandboxSupervisor.get_container(sup, container.id)

      IO.puts("Full conversation: #{inspect(updated.messages)}")

      # Initial "Hello" + "How do I write tests?" + assistant response = 3 messages
      assert length(updated.messages) == 3

      [initial_msg, user_msg, assistant_msg] = updated.messages
      assert initial_msg.role == :user
      assert initial_msg.content == "Hello"
      assert user_msg.role == :user
      assert user_msg.content == "How do I write tests?"
      assert assistant_msg.role == :assistant
      assert assistant_msg.content =~ "ExUnit"
    end
  end
end
