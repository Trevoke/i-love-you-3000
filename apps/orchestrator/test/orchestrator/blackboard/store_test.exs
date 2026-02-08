defmodule Orchestrator.Blackboard.StoreTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard.{Entry, Store}

  setup do
    dir = Path.join(System.tmp_dir!(), "blackboard_store_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{project_path: dir}
  end

  describe "save_entry/3 and load_entry/3" do
    test "round-trips a project-scoped fact", %{project_path: path} do
      entry = Entry.new_fact(%{
        key: "language",
        value: "Elixir",
        category: :architecture,
        source: "human"
      })

      :ok = Store.save_entry(path, nil, entry)
      {:ok, loaded} = Store.load_entry(path, nil, entry.id)

      assert loaded.id == entry.id
      assert loaded.key == "language"
      assert loaded.value == "Elixir"
    end

    test "round-trips a run-scoped entry", %{project_path: path} do
      entry = Entry.new_fact(%{
        key: "temp_key",
        value: "temp_value",
        category: :convention,
        source: "agent:worker-1",
        scope: :run,
        run_id: "run-abc"
      })

      :ok = Store.save_entry(path, "run-abc", entry)
      {:ok, loaded} = Store.load_entry(path, "run-abc", entry.id)

      assert loaded.key == "temp_key"
    end

    test "returns error for missing entry", %{project_path: path} do
      assert {:error, :not_found} = Store.load_entry(path, nil, "bb-nonexistent")
    end
  end

  describe "list_entries/2" do
    test "lists all project-scoped entries", %{project_path: path} do
      e1 = Entry.new_fact(%{key: "a", value: "1", category: :convention, source: "human"})
      e2 = Entry.new_note(%{title: "B", body: "note", tags: [], source: "human"})

      :ok = Store.save_entry(path, nil, e1)
      :ok = Store.save_entry(path, nil, e2)

      entries = Store.list_entries(path, nil)
      ids = Enum.map(entries, & &1.id)

      assert e1.id in ids
      assert e2.id in ids
    end

    test "lists run-scoped entries", %{project_path: path} do
      entry = Entry.new_fact(%{key: "x", value: "y", category: :tooling, source: "agent:w1", scope: :run, run_id: "run-1"})
      :ok = Store.save_entry(path, "run-1", entry)

      entries = Store.list_entries(path, "run-1")
      assert length(entries) == 1
    end

    test "returns empty list when no entries exist", %{project_path: path} do
      assert Store.list_entries(path, nil) == []
    end
  end

  describe "search/3" do
    test "finds entries by keyword in key, title, tags, and body", %{project_path: path} do
      e1 = Entry.new_fact(%{key: "http_client", value: "Req", category: :dependency, source: "human"})
      e2 = Entry.new_note(%{title: "Retry patterns", body: "exponential backoff", tags: ["resilience"], source: "human"})
      e3 = Entry.new_fact(%{key: "database", value: "PostgreSQL", category: :dependency, source: "human"})

      :ok = Store.save_entry(path, nil, e1)
      :ok = Store.save_entry(path, nil, e2)
      :ok = Store.save_entry(path, nil, e3)

      # Search by key
      results = Store.search(path, nil, "http")
      assert length(results) == 1
      assert hd(results).id == e1.id

      # Search by tag
      results = Store.search(path, nil, "resilience")
      assert length(results) == 1
      assert hd(results).id == e2.id

      # Search by body content
      results = Store.search(path, nil, "backoff")
      assert length(results) == 1
      assert hd(results).id == e2.id

      # Search across project + run scope
      e4 = Entry.new_fact(%{key: "http_timeout", value: "30s", category: :convention, source: "agent:w1", scope: :run, run_id: "run-1"})
      :ok = Store.save_entry(path, "run-1", e4)

      results = Store.search(path, "run-1", "http")
      ids = Enum.map(results, & &1.id)
      assert e1.id in ids
      assert e4.id in ids
    end
  end

  describe "find_fact_by_key/3" do
    test "finds a fact by its key", %{project_path: path} do
      entry = Entry.new_fact(%{key: "language", value: "Elixir", category: :architecture, source: "human"})
      :ok = Store.save_entry(path, nil, entry)

      {:ok, found} = Store.find_fact_by_key(path, nil, "language")
      assert found.id == entry.id
    end

    test "returns error when key not found", %{project_path: path} do
      assert {:error, :not_found} = Store.find_fact_by_key(path, nil, "missing")
    end
  end

  describe "promote_run_entries/2" do
    test "copies run entries to project scope, upserting facts by key", %{project_path: path} do
      # Existing project fact
      existing = Entry.new_fact(%{key: "http_client", value: "HTTPoison", category: :dependency, source: "human"})
      :ok = Store.save_entry(path, nil, existing)

      # Run entries: one fact that overwrites, one note that appends
      run_fact = Entry.new_fact(%{key: "http_client", value: "Req", category: :dependency, source: "agent:w1", scope: :run, run_id: "run-1"})
      run_note = Entry.new_note(%{title: "Discovery", body: "Found a bug", tags: ["bug"], source: "agent:w2", scope: :run, run_id: "run-1"})

      :ok = Store.save_entry(path, "run-1", run_fact)
      :ok = Store.save_entry(path, "run-1", run_note)

      :ok = Store.promote_run_entries(path, "run-1")

      # The project fact should now have the run's value
      {:ok, fact} = Store.find_fact_by_key(path, nil, "http_client")
      assert fact.value == "Req"

      # The note should be in project scope now
      entries = Store.list_entries(path, nil)
      note_ids = entries |> Enum.filter(& &1.type == :note) |> Enum.map(& &1.id)
      assert run_note.id in note_ids
    end
  end
end
