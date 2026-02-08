defmodule Orchestrator.Blackboard.EntryTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard.Entry

  describe "new_fact/1" do
    test "creates a fact entry with required fields" do
      entry = Entry.new_fact(%{
        key: "http_client",
        value: "Req",
        category: :dependency,
        rationale: "Chosen over HTTPoison for streaming support",
        source: "agent:worker-abc123"
      })

      assert entry.id =~ ~r/^bb-/
      assert entry.type == :fact
      assert entry.key == "http_client"
      assert entry.value == "Req"
      assert entry.category == :dependency
      assert entry.rationale == "Chosen over HTTPoison for streaming support"
      assert entry.scope == :project
      assert entry.provenance.source == "agent:worker-abc123"
      assert entry.provenance.created_at
      assert entry.provenance.updated_at
    end

    test "allows run scope" do
      entry = Entry.new_fact(%{
        key: "test_key",
        value: "test_value",
        category: :convention,
        source: "human",
        scope: :run,
        run_id: "run-123"
      })

      assert entry.scope == :run
      assert entry.provenance.run_id == "run-123"
    end
  end

  describe "new_note/1" do
    test "creates a note entry with required fields" do
      entry = Entry.new_note(%{
        title: "Exponential backoff pattern",
        body: "The adapter uses exponential backoff with a 30s ceiling.",
        tags: ["retry", "adapter"],
        source: "agent:worker-def456"
      })

      assert entry.id =~ ~r/^bb-/
      assert entry.type == :note
      assert entry.title == "Exponential backoff pattern"
      assert entry.body == "The adapter uses exponential backoff with a 30s ceiling."
      assert entry.tags == ["retry", "adapter"]
    end
  end

  describe "serialization" do
    test "round-trips a fact through to_map/from_map" do
      entry = Entry.new_fact(%{
        key: "language",
        value: "Elixir",
        category: :architecture,
        source: "human"
      })

      restored = entry |> Entry.to_map() |> Entry.from_map()

      assert restored.id == entry.id
      assert restored.type == :fact
      assert restored.key == "language"
      assert restored.value == "Elixir"
      assert restored.category == :architecture
      assert restored.scope == :project
      assert restored.provenance.source == "human"
    end

    test "round-trips a note through to_map/from_map" do
      entry = Entry.new_note(%{
        title: "Test patterns",
        body: "Use ExUnit.Case with async: true",
        tags: ["testing"],
        source: "agent:worker-xyz"
      })

      restored = entry |> Entry.to_map() |> Entry.from_map()

      assert restored.type == :note
      assert restored.title == "Test patterns"
      assert restored.body == "Use ExUnit.Case with async: true"
      assert restored.tags == ["testing"]
    end
  end

  describe "update/3" do
    test "updates a fact value and provenance" do
      entry = Entry.new_fact(%{
        key: "http_client",
        value: "HTTPoison",
        category: :dependency,
        source: "human"
      })

      updated = Entry.update(entry, %{value: "Req"}, "agent:worker-abc")

      assert updated.value == "Req"
      assert updated.provenance.updated_at != entry.provenance.updated_at
      assert updated.provenance.source == "agent:worker-abc"
      # id and created_at don't change
      assert updated.id == entry.id
      assert updated.provenance.created_at == entry.provenance.created_at
    end

    test "updates a note body" do
      entry = Entry.new_note(%{
        title: "Retry patterns",
        body: "Old body",
        tags: ["retry"],
        source: "human"
      })

      updated = Entry.update(entry, %{body: "New body", tags: ["retry", "resilience"]}, "human")

      assert updated.body == "New body"
      assert updated.tags == ["retry", "resilience"]
    end
  end
end
