# Blackboard Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a shared knowledge store that parallel agents can query via MCP tools and subscribe to for live update notifications.

**Architecture:** A per-project Blackboard GenServer manages entries and subscriptions. A standalone Plug-based HTTP server on port 4003 speaks MCP protocol (JSON-RPC), routing tool calls to the GenServer. Agents connect via `host.docker.internal:4003`. Entries persist as JSON files under `.ilyk3k/blackboard/`.

**Tech Stack:** Elixir/OTP GenServer, Plug + Bandit for HTTP, Jason for JSON, MCP Streamable HTTP transport (JSON-RPC over HTTP POST), Phoenix PubSub for internal events.

**Design doc:** `docs/plans/2026-02-07-blackboard-design.md`

---

## Task 1: Entry Data Structure

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/blackboard/entry.ex`
- Test: `apps/orchestrator/test/orchestrator/blackboard/entry_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard/entry_test.exs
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
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/entry_test.exs`
Expected: Compilation error — `Orchestrator.Blackboard.Entry` does not exist.

**Step 3: Write the implementation**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard/entry.ex
defmodule Orchestrator.Blackboard.Entry do
  @moduledoc """
  Data structure for blackboard entries (facts and notes).
  """

  @type provenance :: %{
          source: String.t(),
          run_id: String.t() | nil,
          created_at: DateTime.t(),
          updated_at: DateTime.t()
        }

  @type t :: %__MODULE__{
          id: String.t(),
          type: :fact | :note,
          # Fact fields
          key: String.t() | nil,
          value: String.t() | nil,
          category: atom() | nil,
          rationale: String.t() | nil,
          # Note fields
          title: String.t() | nil,
          body: String.t() | nil,
          tags: [String.t()],
          # Common fields
          scope: :project | :run,
          deprecated: boolean(),
          provenance: provenance()
        }

  @enforce_keys [:id, :type, :provenance]
  defstruct [
    :id,
    :type,
    :key,
    :value,
    :category,
    :rationale,
    :title,
    :body,
    tags: [],
    scope: :project,
    deprecated: false,
    provenance: nil
  ]

  @categories ~w(convention architecture dependency tooling gotcha decision)a

  def new_fact(attrs) do
    now = DateTime.utc_now()

    %__MODULE__{
      id: generate_id(),
      type: :fact,
      key: Map.fetch!(attrs, :key),
      value: Map.fetch!(attrs, :value),
      category: Map.fetch!(attrs, :category),
      rationale: Map.get(attrs, :rationale),
      scope: Map.get(attrs, :scope, :project),
      provenance: %{
        source: Map.fetch!(attrs, :source),
        run_id: Map.get(attrs, :run_id),
        created_at: now,
        updated_at: now
      }
    }
  end

  def new_note(attrs) do
    now = DateTime.utc_now()

    %__MODULE__{
      id: generate_id(),
      type: :note,
      title: Map.fetch!(attrs, :title),
      body: Map.fetch!(attrs, :body),
      tags: Map.get(attrs, :tags, []),
      scope: Map.get(attrs, :scope, :project),
      provenance: %{
        source: Map.fetch!(attrs, :source),
        run_id: Map.get(attrs, :run_id),
        created_at: now,
        updated_at: now
      }
    }
  end

  def update(%__MODULE__{} = entry, changes, source) do
    now = DateTime.utc_now()

    entry
    |> Map.merge(Map.take(changes, [:value, :body, :tags, :rationale, :category, :deprecated]))
    |> Map.update!(:provenance, fn p ->
      %{p | updated_at: now, source: source}
    end)
  end

  def to_map(%__MODULE__{} = entry) do
    %{
      "id" => entry.id,
      "type" => Atom.to_string(entry.type),
      "key" => entry.key,
      "value" => entry.value,
      "category" => if(entry.category, do: Atom.to_string(entry.category)),
      "rationale" => entry.rationale,
      "title" => entry.title,
      "body" => entry.body,
      "tags" => entry.tags,
      "scope" => Atom.to_string(entry.scope),
      "deprecated" => entry.deprecated,
      "provenance" => %{
        "source" => entry.provenance.source,
        "run_id" => entry.provenance.run_id,
        "created_at" => datetime_to_string(entry.provenance.created_at),
        "updated_at" => datetime_to_string(entry.provenance.updated_at)
      }
    }
  end

  def from_map(map) do
    %__MODULE__{
      id: map["id"],
      type: String.to_existing_atom(map["type"]),
      key: map["key"],
      value: map["value"],
      category: if(map["category"], do: String.to_existing_atom(map["category"])),
      rationale: map["rationale"],
      title: map["title"],
      body: map["body"],
      tags: map["tags"] || [],
      scope: String.to_existing_atom(map["scope"] || "project"),
      deprecated: map["deprecated"] || false,
      provenance: %{
        source: map["provenance"]["source"],
        run_id: map["provenance"]["run_id"],
        created_at: string_to_datetime(map["provenance"]["created_at"]),
        updated_at: string_to_datetime(map["provenance"]["updated_at"])
      }
    }
  end

  defp generate_id do
    "bb-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
  end

  defp datetime_to_string(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp datetime_to_string(nil), do: nil

  defp string_to_datetime(nil), do: nil
  defp string_to_datetime(str) do
    {:ok, dt, _} = DateTime.from_iso8601(str)
    dt
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/entry_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard/entry.ex apps/orchestrator/test/orchestrator/blackboard/entry_test.exs
git commit -m "feat(blackboard): add Entry data structure with fact/note types and serialization"
```

---

## Task 2: Blackboard Store (File Persistence)

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/blackboard/store.ex`
- Test: `apps/orchestrator/test/orchestrator/blackboard/store_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard/store_test.exs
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
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/store_test.exs`
Expected: Compilation error — `Orchestrator.Blackboard.Store` does not exist.

**Step 3: Write the implementation**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard/store.ex
defmodule Orchestrator.Blackboard.Store do
  @moduledoc """
  File-based persistence for blackboard entries.

  Project entries:  .ilyk3k/blackboard/entries/{id}.json
  Run entries:      .ilyk3k/runs/{run_id}/blackboard/entries/{id}.json
  """

  alias Orchestrator.Blackboard.Entry

  @blackboard_dir ".ilyk3k/blackboard"
  @runs_dir ".ilyk3k/runs"

  @spec save_entry(String.t(), String.t() | nil, Entry.t()) :: :ok
  def save_entry(project_path, run_id, %Entry{} = entry) do
    dir = entries_dir(project_path, run_id)
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{entry.id}.json")
    File.write!(path, Jason.encode!(Entry.to_map(entry), pretty: true))
    :ok
  end

  @spec load_entry(String.t(), String.t() | nil, String.t()) :: {:ok, Entry.t()} | {:error, :not_found}
  def load_entry(project_path, run_id, entry_id) do
    path = Path.join(entries_dir(project_path, run_id), "#{entry_id}.json")

    case File.read(path) do
      {:ok, content} ->
        {:ok, content |> Jason.decode!() |> Entry.from_map()}

      {:error, :enoent} ->
        {:error, :not_found}
    end
  end

  @spec list_entries(String.t(), String.t() | nil) :: [Entry.t()]
  def list_entries(project_path, run_id) do
    dir = entries_dir(project_path, run_id)

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.map(fn file ->
          Path.join(dir, file) |> File.read!() |> Jason.decode!() |> Entry.from_map()
        end)

      {:error, :enoent} ->
        []
    end
  end

  @spec search(String.t(), String.t() | nil, String.t()) :: [Entry.t()]
  def search(project_path, run_id, query) do
    query_down = String.downcase(query)

    project_entries = list_entries(project_path, nil)
    run_entries = if run_id, do: list_entries(project_path, run_id), else: []

    (project_entries ++ run_entries)
    |> Enum.filter(&matches_query?(&1, query_down))
  end

  @spec find_fact_by_key(String.t(), String.t() | nil, String.t()) :: {:ok, Entry.t()} | {:error, :not_found}
  def find_fact_by_key(project_path, run_id, key) do
    project_path
    |> list_entries(run_id)
    |> Enum.find(fn entry -> entry.type == :fact && entry.key == key end)
    |> case do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  @spec promote_run_entries(String.t(), String.t()) :: :ok
  def promote_run_entries(project_path, run_id) do
    run_entries = list_entries(project_path, run_id)

    Enum.each(run_entries, fn entry ->
      promoted = %{entry | scope: :project}

      case entry.type do
        :fact ->
          # Upsert: if a project fact with same key exists, replace it
          case find_fact_by_key(project_path, nil, entry.key) do
            {:ok, existing} ->
              updated = Entry.update(existing, %{value: entry.value, rationale: entry.rationale}, entry.provenance.source)
              save_entry(project_path, nil, updated)

            {:error, :not_found} ->
              save_entry(project_path, nil, promoted)
          end

        :note ->
          save_entry(project_path, nil, promoted)
      end
    end)

    :ok
  end

  defp entries_dir(project_path, nil), do: Path.join([project_path, @blackboard_dir, "entries"])
  defp entries_dir(project_path, run_id), do: Path.join([project_path, @runs_dir, run_id, "blackboard", "entries"])

  defp matches_query?(entry, query) do
    searchable = [
      entry.key,
      entry.value,
      entry.title,
      entry.body,
      entry.rationale,
      if(entry.category, do: Atom.to_string(entry.category))
      | entry.tags
    ]

    searchable
    |> Enum.reject(&is_nil/1)
    |> Enum.any?(fn field -> field |> String.downcase() |> String.contains?(query) end)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/store_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard/store.ex apps/orchestrator/test/orchestrator/blackboard/store_test.exs
git commit -m "feat(blackboard): add file-based Store for entry persistence and search"
```

---

## Task 3: Blackboard GenServer

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/blackboard.ex`
- Test: `apps/orchestrator/test/orchestrator/blackboard_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard_test.exs
defmodule Orchestrator.BlackboardTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.Entry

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
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard_test.exs`
Expected: Compilation error — `Orchestrator.Blackboard` does not exist.

**Step 3: Write the implementation**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard.ex
defmodule Orchestrator.Blackboard do
  @moduledoc """
  Per-project shared knowledge store for parallel agents.

  Manages entries (facts and notes), tracks subscriptions, and queues
  nudges when subscribed entries are updated.
  """

  use GenServer
  require Logger

  alias Orchestrator.Blackboard.{Entry, Store}

  defstruct [
    :project_id,
    :project_path,
    :pubsub,
    :run_id,
    # %{entry_id => MapSet.t(container_id)}
    subscriptions: %{},
    # %{container_id => [%{entry_id, summary, updated_at}]}
    pending_nudges: %{}
  ]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc "Create a new entry. Facts with existing keys are upserted."
  def post(server, attrs), do: GenServer.call(server, {:post, attrs})

  @doc "Read an entry by ID. Optionally subscribe with subscriber_id."
  def read(server, entry_id, opts \\ []), do: GenServer.call(server, {:read, entry_id, opts})

  @doc "Search entries by keyword."
  def search(server, query, opts \\ []), do: GenServer.call(server, {:search, query, opts})

  @doc "Update an entry by ID."
  def update(server, entry_id, changes, summary, source),
    do: GenServer.call(server, {:update, entry_id, changes, summary, source})

  @doc "Retrieve and clear pending nudges for a container."
  def pending_nudges(server, container_id),
    do: GenServer.call(server, {:pending_nudges, container_id})

  @doc "Remove all subscriptions for a container."
  def unsubscribe(server, container_id),
    do: GenServer.cast(server, {:unsubscribe, container_id})

  @doc "Set the current run ID for run-scoped operations."
  def set_run(server, run_id), do: GenServer.cast(server, {:set_run, run_id})

  @doc "Promote all run-scoped entries to project scope."
  def promote_run(server, run_id), do: GenServer.call(server, {:promote_run, run_id})

  # Server callbacks

  @impl true
  def init(opts) do
    state = %__MODULE__{
      project_id: Keyword.fetch!(opts, :project_id),
      project_path: Keyword.fetch!(opts, :project_path),
      pubsub: Keyword.get(opts, :pubsub)
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:post, attrs}, _from, state) do
    run_id = if Map.get(attrs, :scope) == :run, do: state.run_id

    case attrs.type do
      :fact ->
        # Check for existing fact with same key (upsert)
        case Store.find_fact_by_key(state.project_path, run_id, attrs.key) do
          {:ok, existing} ->
            updated = Entry.update(existing, Map.take(attrs, [:value, :rationale, :category]), attrs.source)
            :ok = Store.save_entry(state.project_path, run_id, updated)
            {:reply, {:ok, updated}, maybe_queue_nudges(state, existing.id, "Fact '#{attrs.key}' updated by #{attrs.source}", attrs.source)}

          {:error, :not_found} ->
            entry = Entry.new_fact(attrs)
            :ok = Store.save_entry(state.project_path, run_id, entry)
            {:reply, {:ok, entry}, state}
        end

      :note ->
        entry = Entry.new_note(attrs)
        :ok = Store.save_entry(state.project_path, run_id, entry)
        {:reply, {:ok, entry}, state}
    end
  end

  @impl true
  def handle_call({:read, entry_id, opts}, _from, state) do
    # Try project scope first, then run scope
    result =
      case Store.load_entry(state.project_path, nil, entry_id) do
        {:ok, entry} -> {:ok, entry}
        {:error, :not_found} when state.run_id != nil ->
          Store.load_entry(state.project_path, state.run_id, entry_id)
        {:error, :not_found} -> {:error, :not_found}
      end

    case result do
      {:ok, entry} ->
        state =
          case Keyword.get(opts, :subscriber_id) do
            nil -> state
            container_id -> add_subscription(state, entry_id, container_id)
          end

        {:reply, {:ok, entry}, state}

      error ->
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:search, query, _opts}, _from, state) do
    results = Store.search(state.project_path, state.run_id, query)
    {:reply, results, state}
  end

  @impl true
  def handle_call({:update, entry_id, changes, summary, source}, _from, state) do
    # Try project scope first, then run scope
    {run_id, result} =
      case Store.load_entry(state.project_path, nil, entry_id) do
        {:ok, entry} -> {nil, {:ok, entry}}
        {:error, :not_found} when state.run_id != nil ->
          {state.run_id, Store.load_entry(state.project_path, state.run_id, entry_id)}
        {:error, :not_found} -> {nil, {:error, :not_found}}
      end

    case result do
      {:ok, entry} ->
        updated = Entry.update(entry, changes, source)
        :ok = Store.save_entry(state.project_path, run_id, updated)
        state = maybe_queue_nudges(state, entry_id, summary, source)
        {:reply, {:ok, updated}, state}

      error ->
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:pending_nudges, container_id}, _from, state) do
    nudges = Map.get(state.pending_nudges, container_id, [])
    state = %{state | pending_nudges: Map.delete(state.pending_nudges, container_id)}
    {:reply, nudges, state}
  end

  @impl true
  def handle_call({:promote_run, run_id}, _from, state) do
    :ok = Store.promote_run_entries(state.project_path, run_id)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:set_run, run_id}, state) do
    {:noreply, %{state | run_id: run_id}}
  end

  @impl true
  def handle_cast({:unsubscribe, container_id}, state) do
    subscriptions =
      state.subscriptions
      |> Enum.map(fn {entry_id, subs} -> {entry_id, MapSet.delete(subs, container_id)} end)
      |> Enum.reject(fn {_, subs} -> MapSet.size(subs) == 0 end)
      |> Map.new()

    pending = Map.delete(state.pending_nudges, container_id)
    {:noreply, %{state | subscriptions: subscriptions, pending_nudges: pending}}
  end

  # Private helpers

  defp add_subscription(state, entry_id, container_id) do
    subs = Map.get(state.subscriptions, entry_id, MapSet.new())
    %{state | subscriptions: Map.put(state.subscriptions, entry_id, MapSet.put(subs, container_id))}
  end

  defp maybe_queue_nudges(state, entry_id, summary, source) do
    subscribers = Map.get(state.subscriptions, entry_id, MapSet.new())
    # Extract container_id from source like "agent:container-abc"
    source_container = case String.split(source, ":", parts: 2) do
      ["agent", container_id] -> container_id
      _ -> nil
    end

    nudge = %{entry_id: entry_id, summary: summary, updated_at: DateTime.utc_now()}

    subscribers
    |> MapSet.delete(source_container)
    |> Enum.reduce(state, fn container_id, acc ->
      existing = Map.get(acc.pending_nudges, container_id, [])
      %{acc | pending_nudges: Map.put(acc.pending_nudges, container_id, existing ++ [nudge])}
    end)
  end
end
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard.ex apps/orchestrator/test/orchestrator/blackboard_test.exs
git commit -m "feat(blackboard): add Blackboard GenServer with subscriptions and nudge queuing"
```

---

## Task 4: MCP Server (Plug Router + HTTP)

This task builds the MCP-protocol HTTP server that agents connect to. It follows the exact pattern from Tidewave's MCP server (`deps/tidewave/lib/tidewave/mcp/server.ex` and `deps/tidewave/lib/tidewave/router.ex`).

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex`
- Create: `apps/orchestrator/lib/orchestrator/blackboard/mcp_router.ex`
- Test: `apps/orchestrator/test/orchestrator/blackboard/mcp_server_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard/mcp_server_test.exs
defmodule Orchestrator.Blackboard.MCPServerTest do
  use ExUnit.Case, async: true
  use Plug.Test

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.MCPRouter

  setup do
    dir = Path.join(System.tmp_dir!(), "mcp_server_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} = Blackboard.start_link(
      project_id: "test-project",
      project_path: dir,
      pubsub: nil
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{blackboard: bb, project_path: dir}
  end

  defp call_mcp(bb, json_rpc) do
    conn =
      conn(:post, "/mcp", Jason.encode!(json_rpc))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> Plug.Conn.put_private(:blackboard_pid, bb)

    MCPRouter.call(conn, MCPRouter.init([]))
  end

  describe "initialize" do
    test "responds with server info and tool list", %{blackboard: bb} do
      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{"protocolVersion" => "2025-03-26"}
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      assert body["result"]["protocolVersion"] == "2025-03-26"
      assert body["result"]["serverInfo"]["name"] =~ "Blackboard"

      tools = body["result"]["tools"]
      tool_names = Enum.map(tools, & &1["name"])
      assert "blackboard_search" in tool_names
      assert "blackboard_read" in tool_names
      assert "blackboard_post" in tool_names
      assert "blackboard_update" in tool_names
    end
  end

  describe "tools/list" do
    test "returns the four blackboard tools", %{blackboard: bb} do
      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 2,
        "method" => "tools/list",
        "params" => %{}
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      tools = body["result"]["tools"]
      assert length(tools) == 4
    end
  end

  describe "tools/call blackboard_post" do
    test "creates a fact and returns it", %{blackboard: bb} do
      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 3,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_post",
          "arguments" => %{
            "type" => "fact",
            "key" => "language",
            "value" => "Elixir",
            "category" => "architecture",
            "source" => "agent:container-1"
          }
        }
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["type"] == "fact"
      assert result["key"] == "language"
    end
  end

  describe "tools/call blackboard_search" do
    test "finds entries by keyword", %{blackboard: bb} do
      Blackboard.post(bb, %{type: :fact, key: "http_client", value: "Req", category: :dependency, source: "human"})

      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 4,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_search",
          "arguments" => %{"query" => "http"}
        }
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      results = Jason.decode!(text)
      assert length(results) == 1
    end
  end

  describe "tools/call blackboard_read" do
    test "reads an entry and creates subscription", %{blackboard: bb} do
      {:ok, entry} = Blackboard.post(bb, %{type: :fact, key: "k", value: "v", category: :convention, source: "human"})

      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 5,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_read",
          "arguments" => %{
            "entry_id" => entry.id,
            "subscriber_id" => "container-xyz"
          }
        }
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["id"] == entry.id
    end
  end

  describe "tools/call blackboard_update" do
    test "updates an entry", %{blackboard: bb} do
      {:ok, entry} = Blackboard.post(bb, %{type: :fact, key: "k", value: "old", category: :convention, source: "human"})

      conn = call_mcp(bb, %{
        "jsonrpc" => "2.0",
        "id" => 6,
        "method" => "tools/call",
        "params" => %{
          "name" => "blackboard_update",
          "arguments" => %{
            "entry_id" => entry.id,
            "value" => "new",
            "summary" => "Updated the value",
            "source" => "agent:container-1"
          }
        }
      })

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)
      text = hd(body["result"]["content"])["text"]
      result = Jason.decode!(text)
      assert result["value"] == "new"
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/mcp_server_test.exs`
Expected: Compilation error — modules don't exist. Also need `plug` dep.

**Step 3: Add plug dependency to orchestrator**

In `apps/orchestrator/mix.exs`, add to deps:

```elixir
{:plug, "~> 1.16"},
{:plug_cowboy, "~> 2.7"}
```

Run: `mix deps.get`

**Step 4: Write the MCP server module**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex
defmodule Orchestrator.Blackboard.MCPServer do
  @moduledoc """
  MCP protocol handler for the Blackboard.

  Implements JSON-RPC message routing for MCP Streamable HTTP transport.
  Follows the same pattern as Tidewave.MCP.Server.
  """

  import Plug.Conn
  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.Entry

  @protocol_version "2025-03-26"

  def tools do
    [
      %{
        name: "blackboard_search",
        description: """
        Search the project knowledge base for entries matching a keyword query.
        Returns a list of entry summaries (id, type, key/title, category/tags, snippet).
        Use this to discover what knowledge is available before reading full entries.
        """,
        inputSchema: %{
          type: "object",
          required: ["query"],
          properties: %{
            query: %{type: "string", description: "Keyword to search for in entry keys, titles, tags, bodies, and categories"}
          }
        }
      },
      %{
        name: "blackboard_read",
        description: """
        Read the full content of a blackboard entry by ID.
        This subscribes you to updates — if another agent modifies this entry, you'll receive a notification.
        Use blackboard_search first to find entry IDs.
        """,
        inputSchema: %{
          type: "object",
          required: ["entry_id"],
          properties: %{
            entry_id: %{type: "string", description: "The ID of the entry to read (e.g. bb-a1b2c3)"},
            subscriber_id: %{type: "string", description: "Your container ID for subscription notifications"}
          }
        }
      },
      %{
        name: "blackboard_post",
        description: """
        Create a new knowledge entry on the project blackboard.
        For facts: if a fact with the same key already exists, it will be updated (upsert).
        For notes: always creates a new entry.

        Entry types:
        - fact: A structured key-value pair (e.g. "http_client" = "Req")
        - note: A longer freeform entry with title and body

        Categories for facts: convention, architecture, dependency, tooling, gotcha, decision
        """,
        inputSchema: %{
          type: "object",
          required: ["type", "source"],
          properties: %{
            type: %{type: "string", enum: ["fact", "note"], description: "Entry type"},
            key: %{type: "string", description: "Fact key (required for facts)"},
            value: %{type: "string", description: "Fact value (required for facts)"},
            category: %{type: "string", description: "Fact category (required for facts)"},
            rationale: %{type: "string", description: "Why this fact is what it is (optional)"},
            title: %{type: "string", description: "Note title (required for notes)"},
            body: %{type: "string", description: "Note body in markdown (required for notes)"},
            tags: %{type: "array", items: %{type: "string"}, description: "Tags for notes (optional)"},
            source: %{type: "string", description: "Who is creating this entry (e.g. agent:container-id)"},
            scope: %{type: "string", enum: ["project", "run"], description: "Entry scope (default: project)"}
          }
        }
      },
      %{
        name: "blackboard_update",
        description: """
        Update an existing blackboard entry. Provide the entry ID and the fields to change.
        You must provide a summary of what changed — this is sent as a notification to other
        agents who have read this entry.
        """,
        inputSchema: %{
          type: "object",
          required: ["entry_id", "summary", "source"],
          properties: %{
            entry_id: %{type: "string", description: "The ID of the entry to update"},
            value: %{type: "string", description: "New value (for facts)"},
            body: %{type: "string", description: "New body (for notes)"},
            tags: %{type: "array", items: %{type: "string"}, description: "New tags (for notes)"},
            rationale: %{type: "string", description: "New rationale (for facts)"},
            summary: %{type: "string", description: "Short description of what changed (sent to subscribers)"},
            source: %{type: "string", description: "Who is making this update (e.g. agent:container-id)"}
          }
        }
      }
    ]
  end

  def handle_message(%{"method" => "initialize", "id" => id, "params" => params}, _bb) do
    case params["protocolVersion"] do
      v when v >= @protocol_version ->
        {:ok, %{
          jsonrpc: "2.0",
          id: id,
          result: %{
            protocolVersion: @protocol_version,
            capabilities: %{tools: %{listChanged: false}},
            serverInfo: %{name: "Blackboard MCP Server", version: "0.1.0"},
            tools: tools()
          }
        }}

      _ ->
        {:error, %{jsonrpc: "2.0", id: id, error: %{code: -32600, message: "Unsupported protocol version"}}}
    end
  end

  def handle_message(%{"method" => "notifications/initialized"}, _bb), do: {:ok, nil}
  def handle_message(%{"method" => "notifications/cancelled"}, _bb), do: {:ok, nil}

  def handle_message(%{"method" => "ping", "id" => id}, _bb) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{}}}
  end

  def handle_message(%{"method" => "tools/list", "id" => id}, _bb) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{tools: tools()}}}
  end

  def handle_message(%{"method" => "tools/call", "id" => id, "params" => params}, bb) do
    result = call_tool(params["name"], params["arguments"] || %{}, bb)
    result_or_error(id, result)
  end

  def handle_message(%{"id" => id}, _bb) do
    {:error, %{jsonrpc: "2.0", id: id, error: %{code: -32601, message: "Method not found"}}}
  end

  # Tool implementations

  defp call_tool("blackboard_search", %{"query" => query}, bb) do
    results = Blackboard.search(bb, query)
    summaries = Enum.map(results, &summarize_entry/1)
    {:ok, Jason.encode!(summaries)}
  end

  defp call_tool("blackboard_read", %{"entry_id" => id} = args, bb) do
    opts = if args["subscriber_id"], do: [subscriber_id: args["subscriber_id"]], else: []
    case Blackboard.read(bb, id, opts) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, :not_found} -> {:error, "Entry not found: #{id}"}
    end
  end

  defp call_tool("blackboard_post", args, bb) do
    attrs = parse_post_attrs(args)
    case Blackboard.post(bb, attrs) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, reason} -> {:error, "Failed to create entry: #{inspect(reason)}"}
    end
  end

  defp call_tool("blackboard_update", %{"entry_id" => id, "summary" => summary, "source" => source} = args, bb) do
    changes =
      args
      |> Map.take(["value", "body", "tags", "rationale"])
      |> Enum.map(fn {k, v} -> {String.to_existing_atom(k), v} end)
      |> Map.new()

    case Blackboard.update(bb, id, changes, summary, source) do
      {:ok, entry} -> {:ok, Jason.encode!(Entry.to_map(entry))}
      {:error, :not_found} -> {:error, "Entry not found: #{id}"}
    end
  end

  defp call_tool(name, _args, _bb) do
    {:error, "Unknown tool: #{name}"}
  end

  defp parse_post_attrs(%{"type" => "fact"} = args) do
    %{
      type: :fact,
      key: args["key"],
      value: args["value"],
      category: String.to_existing_atom(args["category"]),
      rationale: args["rationale"],
      source: args["source"],
      scope: if(args["scope"] == "run", do: :run, else: :project)
    }
  end

  defp parse_post_attrs(%{"type" => "note"} = args) do
    %{
      type: :note,
      title: args["title"],
      body: args["body"],
      tags: args["tags"] || [],
      source: args["source"],
      scope: if(args["scope"] == "run", do: :run, else: :project)
    }
  end

  defp summarize_entry(%Entry{type: :fact} = e) do
    %{id: e.id, type: "fact", key: e.key, category: Atom.to_string(e.category), snippet: e.value}
  end

  defp summarize_entry(%Entry{type: :note} = e) do
    snippet = if e.body && String.length(e.body) > 100, do: String.slice(e.body, 0, 100) <> "...", else: e.body
    %{id: e.id, type: "note", title: e.title, tags: e.tags, snippet: snippet}
  end

  defp result_or_error(id, {:ok, text}) when is_binary(text) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{content: [%{type: "text", text: text}]}}}
  end

  defp result_or_error(id, {:error, message}) when is_binary(message) do
    {:ok, %{jsonrpc: "2.0", id: id, result: %{content: [%{type: "text", text: message}], isError: true}}}
  end
end
```

**Step 5: Write the Plug router**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard/mcp_router.ex
defmodule Orchestrator.Blackboard.MCPRouter do
  @moduledoc """
  Plug router for the Blackboard MCP HTTP endpoint.
  """

  use Plug.Router
  require Logger

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason
  plug :dispatch

  get "/mcp" do
    # MCP Streamable HTTP: GET returns 405 when SSE is not supported
    send_resp(conn, 405, "Method Not Allowed")
  end

  post "/mcp" do
    bb = conn.private[:blackboard_pid]
    params = conn.body_params

    case validate_jsonrpc(params) do
      {:ok, message} ->
        case Orchestrator.Blackboard.MCPServer.handle_message(message, bb) do
          {:ok, nil} ->
            conn |> put_resp_content_type("application/json") |> send_resp(202, Jason.encode!(%{status: "ok"}))

          {:ok, response} ->
            conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(response))

          {:error, error_response} ->
            conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(error_response))
        end

      {:error, :invalid_jsonrpc} ->
        error = %{jsonrpc: "2.0", id: nil, error: %{code: -32600, message: "Invalid JSON-RPC message"}}
        conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(error))
    end
  end

  match _ do
    send_resp(conn, 404, "Not Found")
  end

  defp validate_jsonrpc(%{"jsonrpc" => "2.0"} = msg) do
    cond do
      Map.has_key?(msg, "id") and Map.has_key?(msg, "method") -> {:ok, msg}
      not Map.has_key?(msg, "id") and Map.has_key?(msg, "method") -> {:ok, msg}
      true -> {:error, :invalid_jsonrpc}
    end
  end

  defp validate_jsonrpc(_), do: {:error, :invalid_jsonrpc}
end
```

**Step 6: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/mcp_server_test.exs`
Expected: All tests pass.

**Step 7: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex apps/orchestrator/lib/orchestrator/blackboard/mcp_router.ex apps/orchestrator/test/orchestrator/blackboard/mcp_server_test.exs apps/orchestrator/mix.exs mix.lock
git commit -m "feat(blackboard): add MCP server with JSON-RPC transport and four blackboard tools"
```

---

## Task 5: Wire Blackboard into Supervision Tree and HTTP Listener

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/project_supervisor.ex` — add Blackboard as child
- Modify: `apps/orchestrator/lib/orchestrator/application.ex` — start MCP HTTP listener
- Create: `apps/orchestrator/lib/orchestrator/blackboard/http_endpoint.ex` — Bandit listener
- Test: `apps/orchestrator/test/orchestrator/blackboard/http_endpoint_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard/http_endpoint_test.exs
defmodule Orchestrator.Blackboard.HTTPEndpointTest do
  use ExUnit.Case

  alias Orchestrator.Blackboard

  setup do
    dir = Path.join(System.tmp_dir!(), "http_endpoint_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} = Blackboard.start_link(
      project_id: "test-project",
      project_path: dir,
      pubsub: nil
    )

    # Start the HTTP endpoint on a random port
    {:ok, endpoint} = Orchestrator.Blackboard.HTTPEndpoint.start_link(port: 0, blackboard_registry: nil, default_blackboard: bb)
    port = Orchestrator.Blackboard.HTTPEndpoint.port(endpoint)

    on_exit(fn -> File.rm_rf!(dir) end)
    %{port: port, blackboard: bb}
  end

  test "responds to MCP initialize over HTTP", %{port: port} do
    body = Jason.encode!(%{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "initialize",
      "params" => %{"protocolVersion" => "2025-03-26"}
    })

    {:ok, resp} = http_post(port, "/mcp", body)
    assert resp.status == 200
    result = Jason.decode!(resp.body)
    assert result["result"]["serverInfo"]["name"] =~ "Blackboard"
  end

  test "responds to tool call over HTTP", %{port: port, blackboard: bb} do
    Blackboard.post(bb, %{type: :fact, key: "test_key", value: "test_value", category: :convention, source: "human"})

    body = Jason.encode!(%{
      "jsonrpc" => "2.0",
      "id" => 2,
      "method" => "tools/call",
      "params" => %{
        "name" => "blackboard_search",
        "arguments" => %{"query" => "test"}
      }
    })

    {:ok, resp} = http_post(port, "/mcp", body)
    assert resp.status == 200
    result = Jason.decode!(resp.body)
    text = hd(result["result"]["content"])["text"]
    entries = Jason.decode!(text)
    assert length(entries) >= 1
  end

  defp http_post(port, path, body) do
    url = "http://127.0.0.1:#{port}#{path}"
    Req.post(url, body: body, headers: [{"content-type", "application/json"}, {"accept", "application/json"}])
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/http_endpoint_test.exs`
Expected: Compilation error — `HTTPEndpoint` doesn't exist.

**Step 3: Add bandit dependency to orchestrator**

In `apps/orchestrator/mix.exs`, add to deps:

```elixir
{:bandit, "~> 1.5"}
```

Run: `mix deps.get`

Note: `plug` may already be a transitive dependency via `bandit`. Check and keep only what's needed.

**Step 4: Write the HTTP endpoint**

```elixir
# apps/orchestrator/lib/orchestrator/blackboard/http_endpoint.ex
defmodule Orchestrator.Blackboard.HTTPEndpoint do
  @moduledoc """
  HTTP listener for the Blackboard MCP server.

  Starts a Bandit HTTP server that routes MCP requests to the appropriate
  per-project Blackboard GenServer.
  """

  require Logger

  def start_link(opts) do
    port = Keyword.get(opts, :port, 4003)
    default_blackboard = Keyword.get(opts, :default_blackboard)
    blackboard_registry = Keyword.get(opts, :blackboard_registry)

    plug_opts = %{
      default_blackboard: default_blackboard,
      blackboard_registry: blackboard_registry
    }

    bandit_opts = [
      plug: {__MODULE__.Plug, plug_opts},
      port: port,
      ip: {127, 0, 0, 1},
      scheme: :http
    ]

    case Bandit.start_link(bandit_opts) do
      {:ok, pid} ->
        Logger.info("Blackboard MCP server listening on http://127.0.0.1:#{port}/mcp")
        {:ok, pid}

      error ->
        error
    end
  end

  def port(pid) do
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    port
  end

  defmodule Plug do
    @moduledoc false
    @behaviour Plug

    def init(opts), do: opts

    def call(conn, opts) do
      bb = resolve_blackboard(conn, opts)

      conn
      |> Elixir.Plug.Conn.put_private(:blackboard_pid, bb)
      |> Orchestrator.Blackboard.MCPRouter.call(Orchestrator.Blackboard.MCPRouter.init([]))
    end

    # Resolve which Blackboard GenServer to use.
    # For now, uses a project_id query param or header to look up via Registry.
    # Falls back to default_blackboard for testing.
    defp resolve_blackboard(conn, opts) do
      conn = Elixir.Plug.Conn.fetch_query_params(conn)
      project_id = conn.query_params["project_id"] || Elixir.Plug.Conn.get_req_header(conn, "x-project-id") |> List.first()

      cond do
        project_id && opts[:blackboard_registry] ->
          case Registry.lookup(Orchestrator.ProjectRegistry, {project_id, :blackboard}) do
            [{pid, _}] -> pid
            _ -> opts[:default_blackboard]
          end

        true ->
          opts[:default_blackboard]
      end
    end
  end
end
```

**Step 5: Add Blackboard to ProjectSupervisor**

In `apps/orchestrator/lib/orchestrator/project_supervisor.ex`, add the Blackboard GenServer as a child alongside BeadsWatcher and PipelineSupervisor. Use the Registry name pattern:

```elixir
{Orchestrator.Blackboard,
 project_id: project_id,
 project_path: project_path,
 pubsub: pubsub,
 name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :blackboard}}}}
```

**Step 6: Add HTTPEndpoint to application.ex**

In `apps/orchestrator/lib/orchestrator/application.ex`, add the HTTP endpoint as a child of the main supervisor:

```elixir
{Orchestrator.Blackboard.HTTPEndpoint, port: blackboard_port()}
```

Add a helper:

```elixir
defp blackboard_port do
  Application.get_env(:orchestrator, :blackboard_port, 4003)
end
```

**Step 7: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/http_endpoint_test.exs`
Expected: All tests pass.

**Step 8: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard/http_endpoint.ex apps/orchestrator/test/orchestrator/blackboard/http_endpoint_test.exs apps/orchestrator/lib/orchestrator/project_supervisor.ex apps/orchestrator/lib/orchestrator/application.ex apps/orchestrator/mix.exs mix.lock
git commit -m "feat(blackboard): add HTTP endpoint, wire into supervision tree"
```

---

## Task 6: Inject MCP Config into Agent Containers

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex` — generate MCP config, pass to runner
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex` — add `--mcp-config` to command
- Test: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs` — test MCP config injection

**Step 1: Write the failing test**

Add a test to the existing PortRunner test file:

```elixir
# In apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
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
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox/port_runner_test.exs`
Expected: First test fails (--mcp-config not in args).

**Step 3: Modify PortRunner.build_command/1**

In `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex`, in `build_command/1`, add after the system prompt injection and before the prompt:

```elixir
# Add MCP config if provided
claude_args =
  if opts[:mcp_config_path] do
    claude_args ++ ["--mcp-config", opts.mcp_config_path]
  else
    claude_args
  end
```

**Step 4: Generate MCP config in SandboxSupervisor**

In `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`, in `handle_call({:spawn_worker, opts}, ...)`:

After building `run_opts`, before calling `state.runner.start(run_opts)`, generate an MCP config file and add it to run_opts:

```elixir
# Generate MCP config for blackboard
mcp_config_path = generate_mcp_config(codebase_path, project_id)

run_opts = Map.put(run_opts, :mcp_config_path, mcp_config_path)
```

Add a private function:

```elixir
@blackboard_port 4003

defp generate_mcp_config(codebase_path, _project_id) do
  config = %{
    "mcpServers" => %{
      "blackboard" => %{
        "type" => "http",
        "url" => "http://host.docker.internal:#{@blackboard_port}/mcp?project_id=#{_project_id}"
      }
    }
  }

  config_dir = Path.join(codebase_path, ".ilyk3k")
  File.mkdir_p!(config_dir)
  config_path = Path.join(config_dir, "mcp-blackboard.json")
  File.write!(config_path, Jason.encode!(config, pretty: true))
  config_path
end
```

**Step 5: Run tests**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox/port_runner_test.exs`
Expected: All tests pass.

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
git commit -m "feat(blackboard): inject MCP config into agent Docker sandboxes"
```

---

## Task 7: Nudge Delivery via Steering

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/blackboard.ex` — add nudge delivery timer
- Test: `apps/orchestrator/test/orchestrator/blackboard_test.exs` — add nudge delivery tests

**Step 1: Write the failing test**

Add to the existing `blackboard_test.exs`:

```elixir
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
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard_test.exs`
Expected: Tests fail — no steer_fn support, no debounce timer.

**Step 3: Add nudge delivery to Blackboard GenServer**

Modify `apps/orchestrator/lib/orchestrator/blackboard.ex`:

1. Add to the struct: `:steer_fn`, `:nudge_debounce_ms`, `nudge_timers: %{}`
2. In `init`, read `steer_fn` and `nudge_debounce_ms` from opts (default debounce: 2000ms)
3. In `maybe_queue_nudges`, after queuing, schedule a debounce timer per container:

```elixir
defp schedule_nudge_delivery(state, container_id) do
  # Cancel existing timer for this container
  case Map.get(state.nudge_timers, container_id) do
    nil -> :ok
    ref -> Process.cancel_timer(ref)
  end

  debounce = state.nudge_debounce_ms || 2000
  ref = Process.send_after(self(), {:deliver_nudges, container_id}, debounce)
  %{state | nudge_timers: Map.put(state.nudge_timers, container_id, ref)}
end
```

4. Add `handle_info({:deliver_nudges, container_id}, state)` that:
   - Pops pending nudges for the container
   - Formats them into a single steering message
   - Calls `state.steer_fn.(container_id, message)` if steer_fn is set
   - Clears the timer

```elixir
@impl true
def handle_info({:deliver_nudges, container_id}, state) do
  nudges = Map.get(state.pending_nudges, container_id, [])
  state = %{state |
    pending_nudges: Map.delete(state.pending_nudges, container_id),
    nudge_timers: Map.delete(state.nudge_timers, container_id)
  }

  if nudges != [] && state.steer_fn do
    message = format_nudge_message(nudges)
    state.steer_fn.(container_id, message)
  end

  {:noreply, state}
end

defp format_nudge_message(nudges) do
  updates =
    nudges
    |> Enum.map(fn n -> "- Entry '#{n.entry_id}' was modified: #{n.summary}" end)
    |> Enum.join("\n")

  "Blackboard update:\n#{updates}\n\nUse your blackboard_read tool to get the full update if relevant to your current work."
end
```

**Step 4: Run tests**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard_test.exs`
Expected: All tests pass.

**Step 5: Wire steer_fn to SandboxSupervisor in production**

In `apps/orchestrator/lib/orchestrator/project_supervisor.ex`, when starting the Blackboard child, pass a `steer_fn` that calls `SandboxSupervisor.steer_agent/3`:

```elixir
steer_fn = fn container_id, message ->
  Orchestrator.SandboxSupervisor.steer_agent(
    Orchestrator.SandboxSupervisor,
    container_id,
    Orchestrator.Sandbox.PortRunner.format_input_message(message)
  )
end

{Orchestrator.Blackboard,
 project_id: project_id,
 project_path: project_path,
 pubsub: pubsub,
 steer_fn: steer_fn,
 name: {:via, Registry, {Orchestrator.ProjectRegistry, {project_id, :blackboard}}}}
```

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard.ex apps/orchestrator/test/orchestrator/blackboard_test.exs apps/orchestrator/lib/orchestrator/project_supervisor.ex
git commit -m "feat(blackboard): add debounced nudge delivery via steering channel"
```

---

## Task 8: Run Lifecycle — Auto-Promotion on Completion

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex` — set run on blackboard, promote on completion
- Test: Add integration test for run lifecycle

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/blackboard/run_lifecycle_test.exs
defmodule Orchestrator.Blackboard.RunLifecycleTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.Store

  setup do
    dir = Path.join(System.tmp_dir!(), "run_lifecycle_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} = Blackboard.start_link(
      project_id: "test-project",
      project_path: dir,
      pubsub: nil
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{bb: bb, project_path: dir}
  end

  test "promote_run copies run entries to project scope", %{bb: bb, project_path: dir} do
    run_id = "run-test-promote"

    # Set the active run
    Blackboard.set_run(bb, run_id)

    # Create a run-scoped entry via the store directly (simulating agent writes)
    entry = Orchestrator.Blackboard.Entry.new_fact(%{
      key: "discovered_pattern",
      value: "Use contexts for boundaries",
      category: :architecture,
      source: "agent:worker-1",
      scope: :run,
      run_id: run_id
    })
    Store.save_entry(dir, run_id, entry)

    # Promote
    :ok = Blackboard.promote_run(bb, run_id)

    # Verify entry is now in project scope
    project_entries = Store.list_entries(dir, nil)
    assert Enum.any?(project_entries, fn e -> e.key == "discovered_pattern" end)
  end

  test "promotion upserts facts by key", %{bb: bb, project_path: dir} do
    # Create an existing project fact
    {:ok, _} = Blackboard.post(bb, %{type: :fact, key: "http_client", value: "HTTPoison", category: :dependency, source: "human"})

    run_id = "run-test-upsert"
    Blackboard.set_run(bb, run_id)

    # Run entry with same key but different value
    entry = Orchestrator.Blackboard.Entry.new_fact(%{
      key: "http_client",
      value: "Req",
      category: :dependency,
      source: "agent:worker-1",
      scope: :run,
      run_id: run_id
    })
    Store.save_entry(dir, run_id, entry)

    :ok = Blackboard.promote_run(bb, run_id)

    # Project fact should now have the run's value
    {:ok, fact} = Store.find_fact_by_key(dir, nil, "http_client")
    assert fact.value == "Req"
  end
end
```

**Step 2: Run test to verify it fails (or passes if promote_run already works)**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/run_lifecycle_test.exs`

**Step 3: Wire into PipelineExecutor**

In `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`:

1. In the pipeline start/init, look up the project's Blackboard via Registry and call `Blackboard.set_run(bb, run_id)`.
2. When the pipeline completes (all units done), call `Blackboard.promote_run(bb, run_id)`.

Find the place where pipeline completion is detected (likely where all units are checked as completed/failed) and add:

```elixir
# After detecting pipeline completion
case Registry.lookup(Orchestrator.ProjectRegistry, {state.project_id, :blackboard}) do
  [{bb_pid, _}] -> Blackboard.promote_run(bb_pid, state.run_id)
  _ -> :ok
end
```

Also when agent containers terminate, call `Blackboard.unsubscribe(bb, container_id)` to clean up subscriptions.

**Step 4: Run tests**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/run_lifecycle_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/blackboard/run_lifecycle_test.exs
git commit -m "feat(blackboard): auto-promote run entries on pipeline completion"
```

---

## Task 9: Events Module Integration

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/events.ex` — add blackboard events

**Step 1: Add blackboard events**

```elixir
# In apps/orchestrator/lib/orchestrator/events.ex

@doc "A blackboard entry was created"
def blackboard_entry_created(project_id, entry_id) do
  {:blackboard_entry_created, project_id, entry_id}
end

@doc "A blackboard entry was updated"
def blackboard_entry_updated(project_id, entry_id, summary) do
  {:blackboard_entry_updated, project_id, entry_id, summary}
end

@doc "Run entries were promoted to project scope"
def blackboard_run_promoted(project_id, run_id) do
  {:blackboard_run_promoted, project_id, run_id}
end
```

**Step 2: Broadcast events from Blackboard GenServer**

In `apps/orchestrator/lib/orchestrator/blackboard.ex`, after successful `post` and `update`, broadcast events via PubSub:

```elixir
defp broadcast(state, event) do
  if state.pubsub do
    Phoenix.PubSub.broadcast(state.pubsub, "blackboard:#{state.project_id}", event)
  end
end
```

Call `broadcast(state, Events.blackboard_entry_created(state.project_id, entry.id))` after post, etc.

**Step 3: Run full test suite**

Run: `cd apps/orchestrator && mix test`
Expected: All tests pass.

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/events.ex apps/orchestrator/lib/orchestrator/blackboard.ex
git commit -m "feat(blackboard): broadcast PubSub events for entry creation and updates"
```

---

## Task 10: Container Identity Injection

Agents need to know their own container ID to pass as `subscriber_id` when reading entries and as `source` when writing. Currently nothing tells an agent who it is.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex` — pass container ID as env var
- Test: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs` — verify env var in command

**Step 1: Write the failing test**

Add to the existing PortRunner test file:

```elixir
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
```

**Step 2: Run test to verify it passes (env injection already works)**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox/port_runner_test.exs`
Expected: Should pass — `build_command` already handles `opts[:env]`.

**Step 3: Add AGENT_CONTAINER_ID to spawn_worker in SandboxSupervisor**

In `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`, in the `handle_call({:spawn_worker, opts}, ...)` handler, after creating the container struct but before building `run_opts`, add the container ID to the env list:

```elixir
# Add container identity for blackboard subscriptions
env = Keyword.get(opts, :env, []) ++ [{"AGENT_CONTAINER_ID", container.id}]

run_opts = %{
  ...
  env: env
}
```

Do the same in `handle_call({:spawn_lead, opts}, ...)`.

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs
git commit -m "feat(blackboard): inject AGENT_CONTAINER_ID env var into agent containers"
```

---

## Task 11: MCP Server Instructions

The MCP protocol's `initialize` response can include `instructions` — a string that tells Claude when and how to use this server's tools. This is the primary mechanism for guiding agent behavior, per [Anthropic's MCP best practices](https://code.claude.com/docs/en/mcp). The tool descriptions say *what* each tool does; the server instructions say *when* and *why* to use them.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex` — add instructions to initialize response
- Test: `apps/orchestrator/test/orchestrator/blackboard/mcp_server_test.exs` — verify instructions present

**Step 1: Write the failing test**

Add to the existing MCP server test:

```elixir
describe "initialize" do
  test "includes server instructions in response", %{blackboard: bb} do
    conn = call_mcp(bb, %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "initialize",
      "params" => %{"protocolVersion" => "2025-03-26"}
    })

    body = Jason.decode!(conn.resp_body)
    instructions = body["result"]["instructions"]

    assert instructions =~ "blackboard"
    assert instructions =~ "blackboard_search"
    assert instructions =~ "AGENT_CONTAINER_ID"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/mcp_server_test.exs`
Expected: Fails — no `instructions` key in initialize response.

**Step 3: Add instructions to the initialize response**

In `apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex`, add an `instructions` field to the `initialize` result:

```elixir
defp server_instructions do
  """
  You have access to a shared project knowledge base called the Blackboard.
  Other agents working in parallel on this project can also read and write to it.

  WHEN TO READ:
  - At the start of your task, search the blackboard for knowledge relevant to your work.
    Run: blackboard_search with keywords related to your task (e.g. "test", "architecture", "convention").
  - Before making a significant decision (choosing a library, establishing a pattern, picking an approach),
    check if a decision has already been recorded.
  - When you encounter something unfamiliar about the codebase, search before investigating from scratch.

  WHEN TO WRITE:
  - When you discover a codebase convention, pattern, or architectural decision that would save
    other agents from re-discovering it.
  - When you make a decision that affects how other agents should work (e.g. choosing an API style,
    establishing a test pattern, selecting a library).
  - When you find a gotcha or non-obvious constraint that others will likely hit.

  HOW TO IDENTIFY YOURSELF:
  - Your container ID is available in the AGENT_CONTAINER_ID environment variable.
  - Use it as the `source` field when posting/updating entries: "agent:<your-container-id>"
  - Use it as the `subscriber_id` field when reading entries so you receive update notifications.

  WHAT NOT TO DO:
  - Don't post trivial or task-specific information (e.g. "I'm working on file X").
  - Don't post information that's only relevant to your specific task and not reusable.
  - Don't update entries unless you have genuinely new or corrected information.

  ENTRY TYPES:
  - Facts: structured key-value pairs for concrete decisions (e.g. key="http_client", value="Req",
    category="dependency"). Categories: convention, architecture, dependency, tooling, gotcha, decision.
  - Notes: longer freeform entries for patterns, explanations, guides. Use tags for discoverability.
  """
end
```

Add `instructions: server_instructions()` to the `result` map in `handle_message` for `"initialize"`.

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator && mix test test/orchestrator/blackboard/mcp_server_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/blackboard/mcp_server.ex apps/orchestrator/test/orchestrator/blackboard/mcp_server_test.exs
git commit -m "feat(blackboard): add MCP server instructions for agent guidance"
```

---

## Task 12: Agent System Prompt Fragment

While MCP server instructions tell Claude about the tools, the agent's own system prompt should reinforce the workflow. This is a lightweight addition — a shared prompt fragment appended to all agent system prompts that mentions the blackboard as part of the work protocol.

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex` — append blackboard prompt fragment
- Test: Verify prompt includes blackboard instructions

**Step 1: Write the failing test**

Add to sandbox supervisor tests:

```elixir
describe "blackboard prompt injection" do
  test "system prompt includes blackboard instructions" do
    # Build a system prompt the same way spawn_worker does
    base_prompt = "You implement work units using test-driven development."
    combined = Orchestrator.SandboxSupervisor.append_blackboard_instructions(base_prompt)

    assert combined =~ "blackboard"
    assert combined =~ "AGENT_CONTAINER_ID"
    assert combined =~ "blackboard_search"
  end

  test "handles nil system prompt" do
    combined = Orchestrator.SandboxSupervisor.append_blackboard_instructions(nil)
    assert combined =~ "blackboard"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox_supervisor_test.exs`
Expected: Fails — function doesn't exist.

**Step 3: Add the function and wire it into spawn**

In `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`:

```elixir
@blackboard_prompt_fragment """

## Shared Knowledge Base (Blackboard)

You have access to a shared knowledge base via MCP tools (blackboard_search, blackboard_read,
blackboard_post, blackboard_update). Other agents working in parallel can also read and write to it.

Before starting work:
1. Read your AGENT_CONTAINER_ID environment variable — use it as your source and subscriber_id.
2. Search the blackboard for knowledge relevant to your task.

During work:
- Post discoveries that would help other agents (conventions, patterns, gotchas, decisions).
- Check the blackboard before making decisions that affect shared code.

The MCP server instructions have full details on when and how to use each tool.
"""

@doc false
def append_blackboard_instructions(nil), do: @blackboard_prompt_fragment
def append_blackboard_instructions(prompt), do: prompt <> @blackboard_prompt_fragment
```

In both `handle_call({:spawn_worker, ...})` and `handle_call({:spawn_lead, ...})`, after loading the system prompt from agent config:

```elixir
system_prompt = append_blackboard_instructions(system_prompt)
```

**Step 4: Run tests**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox_supervisor_test.exs`
Expected: All tests pass.

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "feat(blackboard): append blackboard instructions to all agent system prompts"
```

---

## Summary

| Task | What | Key Files |
|------|------|-----------|
| 1 | Entry data structure | `blackboard/entry.ex` |
| 2 | File persistence & search | `blackboard/store.ex` |
| 3 | Blackboard GenServer | `blackboard.ex` |
| 4 | MCP server (JSON-RPC) | `blackboard/mcp_server.ex`, `mcp_router.ex` |
| 5 | HTTP listener + supervision | `blackboard/http_endpoint.ex`, `project_supervisor.ex`, `application.ex` |
| 6 | Agent container MCP injection | `sandbox_supervisor.ex`, `port_runner.ex` |
| 7 | Nudge delivery via steering | `blackboard.ex` (debounce + steer_fn) |
| 8 | Run lifecycle + promotion | `pipeline_executor.ex` |
| 9 | PubSub events | `events.ex`, `blackboard.ex` |
| 10 | Container identity injection | `sandbox_supervisor.ex` (AGENT_CONTAINER_ID env var) |
| 11 | MCP server instructions | `blackboard/mcp_server.ex` (initialize response instructions) |
| 12 | Agent system prompt fragment | `sandbox_supervisor.ex` (blackboard prompt appended to all agents) |

Tasks 1-3 are pure data/logic with no dependencies on external infrastructure. Task 4-5 adds HTTP. Task 6 wires MCP config into containers. Task 7 adds real-time notifications. Task 8-9 integrate with the pipeline lifecycle. **Tasks 10-12 are the "last mile" that make agents actually use the blackboard**: 10 gives agents their identity, 11 teaches the MCP server to explain itself, 12 puts the workflow into every agent's instructions.
