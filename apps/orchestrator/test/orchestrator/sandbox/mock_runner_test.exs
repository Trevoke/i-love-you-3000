defmodule Orchestrator.Sandbox.MockRunnerTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Sandbox.MockRunner

  describe "start/1" do
    test "returns ok with reference" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/tmp/test",
        image: nil,
        resume_session: nil,
        env: []
      }

      assert {:ok, ref} = MockRunner.start(opts)
      assert is_reference(ref)
    end
  end

  describe "send_input/2" do
    test "accepts input for running sandbox" do
      {:ok, ref} =
        MockRunner.start(%{
          prompt: "Hi",
          codebase_path: "/tmp",
          image: nil,
          resume_session: nil,
          env: []
        })

      assert :ok = MockRunner.send_input(ref, "follow up message")
    end

    test "returns error for unknown ref" do
      unknown_ref = make_ref()
      assert {:error, :not_found} = MockRunner.send_input(unknown_ref, "message")
    end
  end

  describe "stop/1" do
    test "stops running sandbox" do
      {:ok, ref} =
        MockRunner.start(%{
          prompt: "Hi",
          codebase_path: "/tmp",
          image: nil,
          resume_session: nil,
          env: []
        })

      assert :ok = MockRunner.stop(ref)
    end
  end

  describe "get_messages/1" do
    test "returns simulated messages" do
      {:ok, ref} =
        MockRunner.start(%{
          prompt: "Hi",
          codebase_path: "/tmp",
          image: nil,
          resume_session: nil,
          env: []
        })

      messages = MockRunner.get_messages(ref)
      assert is_list(messages)
      assert Enum.any?(messages, &(&1["type"] == "result"))
    end
  end
end
