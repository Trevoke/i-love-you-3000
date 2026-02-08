defmodule Orchestrator.BlackboardTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard

  setup do
    dir = Path.join(System.tmp_dir!(), "blackboard_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, pid} = Blackboard.start_link(
      project_id: "test-project",
      project_path: dir,
      pubsub: nil
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{pid: pid, project_path: dir}
  end

  describe "post/2" do
    test "creates a fact entry", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{
        type: :fact,
        key: "language",
        value: "Elixir",
        category: :architecture,
        source: "human"
      })

      assert entry.id =~ ~r/^bb-/
      assert entry.type == :fact
      assert entry.key == "language"
    end

    test "upserts fact by key", %{pid: pid} do
      {:ok, e1} = Blackboard.post(pid, %{type: :fact, key: "lang", value: "Ruby", category: :architecture, source: "human"})
      {:ok, e2} = Blackboard.post(pid, %{type: :fact, key: "lang", value: "Elixir", category: :architecture, source: "human"})

      # Should have updated the existing entry, not created a new one
      {:ok, found} = Blackboard.read(pid, e1.id)
      assert found.value == "Elixir"
      # e2 should have the same id as e1 (upsert)
      assert e2.id == e1.id
    end

    test "creates a note entry", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{
        type: :note,
        title: "Test patterns",
        body: "Use async: true",
        tags: ["testing"],
        source: "human"
      })

      assert entry.type == :note
      assert entry.title == "Test patterns"
    end
  end

  describe "read/2" do
    test "reads an existing entry", %{pid: pid} do
      {:ok, created} = Blackboard.post(pid, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})
      {:ok, read} = Blackboard.read(pid, created.id)

      assert read.id == created.id
      assert read.key == "k"
    end

    test "returns error for missing entry", %{pid: pid} do
      assert {:error, :not_found} = Blackboard.read(pid, "bb-nonexistent")
    end
  end

  describe "search/2" do
    test "finds entries by keyword", %{pid: pid} do
      {:ok, _} = Blackboard.post(pid, %{type: :fact, key: "http_client", value: "Req", category: :dependency, source: "human"})
      {:ok, _} = Blackboard.post(pid, %{type: :fact, key: "database", value: "Postgres", category: :dependency, source: "human"})

      results = Blackboard.search(pid, "http")
      assert length(results) == 1
      assert hd(results).key == "http_client"
    end
  end

  describe "update/4" do
    test "updates an existing entry", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{type: :fact, key: "k", value: "old", category: :convention, source: "human"})
      {:ok, updated} = Blackboard.update(pid, entry.id, %{value: "new"}, "Changed value", "human")

      assert updated.value == "new"
      {:ok, reread} = Blackboard.read(pid, entry.id)
      assert reread.value == "new"
    end

    test "returns error for missing entry", %{pid: pid} do
      assert {:error, :not_found} = Blackboard.update(pid, "bb-nope", %{value: "x"}, "test", "human")
    end
  end

  describe "subscriptions" do
    test "read creates a subscription, update delivers nudge", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})

      # Subscribe by reading with a subscriber_id
      {:ok, _} = Blackboard.read(pid, entry.id, subscriber_id: "container-abc")

      # Update from a different source
      {:ok, _} = Blackboard.update(pid, entry.id, %{value: "v2"}, "Changed to v2", "agent:other")

      # The Blackboard should have queued a nudge for container-abc
      nudges = Blackboard.pending_nudges(pid, "container-abc")
      assert length(nudges) == 1
      assert hd(nudges).summary == "Changed to v2"
      assert hd(nudges).entry_id == entry.id
    end

    test "updater does not receive nudge for own update", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})

      {:ok, _} = Blackboard.read(pid, entry.id, subscriber_id: "container-abc")
      {:ok, _} = Blackboard.update(pid, entry.id, %{value: "v2"}, "Self update", "agent:container-abc")

      nudges = Blackboard.pending_nudges(pid, "container-abc")
      assert nudges == []
    end

    test "unsubscribe removes subscriptions for a container", %{pid: pid} do
      {:ok, entry} = Blackboard.post(pid, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})
      {:ok, _} = Blackboard.read(pid, entry.id, subscriber_id: "container-abc")

      Blackboard.unsubscribe(pid, "container-abc")
      {:ok, _} = Blackboard.update(pid, entry.id, %{value: "v2"}, "After unsub", "human")

      nudges = Blackboard.pending_nudges(pid, "container-abc")
      assert nudges == []
    end
  end

  describe "nudge delivery" do
    test "delivers nudges via steering callback after debounce" do
      dir = Path.join(System.tmp_dir!(), "nudge_delivery_test_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)

      test_pid = self()
      steer_fn = fn container_id, message ->
        send(test_pid, {:steered, container_id, message})
        :ok
      end

      {:ok, bb} = Blackboard.start_link(
        project_id: "test-project",
        project_path: dir,
        pubsub: nil,
        steer_fn: steer_fn,
        nudge_debounce_ms: 50
      )

      {:ok, entry} = Blackboard.post(bb, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})
      {:ok, _} = Blackboard.read(bb, entry.id, subscriber_id: "container-abc")
      {:ok, _} = Blackboard.update(bb, entry.id, %{value: "v2"}, "Changed to v2", "agent:other")

      # Wait for debounce timer
      assert_receive {:steered, "container-abc", message}, 500
      assert message =~ "Changed to v2"
      assert message =~ entry.id

      File.rm_rf!(dir)
    end

    test "batches multiple nudges into one steering message" do
      dir = Path.join(System.tmp_dir!(), "nudge_batch_test_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)

      test_pid = self()
      steer_fn = fn container_id, message ->
        send(test_pid, {:steered, container_id, message})
        :ok
      end

      {:ok, bb} = Blackboard.start_link(
        project_id: "test-project",
        project_path: dir,
        pubsub: nil,
        steer_fn: steer_fn,
        nudge_debounce_ms: 100
      )

      {:ok, e1} = Blackboard.post(bb, %{type: :fact, key: "a", value: "1", category: :convention, source: "human"})
      {:ok, e2} = Blackboard.post(bb, %{type: :fact, key: "b", value: "2", category: :convention, source: "human"})
      {:ok, _} = Blackboard.read(bb, e1.id, subscriber_id: "container-abc")
      {:ok, _} = Blackboard.read(bb, e2.id, subscriber_id: "container-abc")

      {:ok, _} = Blackboard.update(bb, e1.id, %{value: "1b"}, "Updated a", "agent:other")
      {:ok, _} = Blackboard.update(bb, e2.id, %{value: "2b"}, "Updated b", "agent:other")

      # Should receive ONE message with both updates
      assert_receive {:steered, "container-abc", message}, 500
      assert message =~ "Updated a"
      assert message =~ "Updated b"
      refute_receive {:steered, "container-abc", _}, 200

      File.rm_rf!(dir)
    end
  end
end
