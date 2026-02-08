defmodule Orchestrator.Blackboard.Entry do
  @moduledoc """
  Data structure for blackboard entries (facts and notes).

  Facts represent concrete decisions or knowledge (e.g., "we use Req for HTTP").
  Notes represent observations, patterns, or context (e.g., "the adapter uses
  exponential backoff with a 30s ceiling").

  Each entry carries provenance — who created it, when, and optionally which
  pipeline run it belongs to.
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

  @doc "Creates a new fact entry from a map of attributes."
  @spec new_fact(map()) :: t()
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

  @doc "Creates a new note entry from a map of attributes."
  @spec new_note(map()) :: t()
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

  @doc "Updates an entry with the given changes and records the new source."
  @spec update(t(), map(), String.t()) :: t()
  def update(%__MODULE__{} = entry, changes, source) do
    now = DateTime.utc_now()
    allowed = Map.take(changes, [:value, :body, :tags, :rationale, :category, :deprecated])

    entry
    |> struct!(allowed)
    |> Map.update!(:provenance, fn p ->
      %{p | updated_at: now, source: source}
    end)
  end

  @doc "Serializes an entry to a plain map with string keys."
  @spec to_map(t()) :: map()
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

  @doc "Deserializes an entry from a plain map with string keys."
  @spec from_map(map()) :: t()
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
