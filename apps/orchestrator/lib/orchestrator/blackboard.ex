defmodule Orchestrator.Blackboard do
  @moduledoc """
  Per-project shared knowledge store for parallel agents.

  Manages entries (facts and notes), tracks subscriptions, and queues
  nudges when subscribed entries are updated.
  """

  use GenServer
  require Logger

  alias Orchestrator.Blackboard.{Entry, Store}
  alias Orchestrator.Events

  defstruct [
    :project_id,
    :project_path,
    :pubsub,
    :run_id,
    :steer_fn,
    :nudge_debounce_ms,
    # %{entry_id => MapSet.t(container_id)}
    subscriptions: %{},
    # %{container_id => [%{entry_id, summary, updated_at}]}
    pending_nudges: %{},
    # %{container_id => timer_ref}
    nudge_timers: %{}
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
      pubsub: Keyword.get(opts, :pubsub),
      steer_fn: Keyword.get(opts, :steer_fn),
      nudge_debounce_ms: Keyword.get(opts, :nudge_debounce_ms, 2000)
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:post, attrs}, _from, state) do
    run_id = if Map.get(attrs, :scope) == :run, do: state.run_id

    case attrs.type do
      :fact ->
        case Store.find_fact_by_key(state.project_path, run_id, attrs.key) do
          {:ok, existing} ->
            updated = Entry.update(existing, Map.take(attrs, [:value, :rationale, :category]), attrs.source)
            :ok = Store.save_entry(state.project_path, run_id, updated)

            broadcast(state, Events.blackboard_entry_updated(
              state.project_id, existing.id, "Fact '#{attrs.key}' updated by #{attrs.source}"))

            state =
              maybe_queue_nudges(
                state,
                existing.id,
                "Fact '#{attrs.key}' updated by #{attrs.source}",
                attrs.source
              )

            {:reply, {:ok, updated}, state}

          {:error, :not_found} ->
            entry = Entry.new_fact(attrs)
            :ok = Store.save_entry(state.project_path, run_id, entry)
            broadcast(state, Events.blackboard_entry_created(state.project_id, entry.id))
            {:reply, {:ok, entry}, state}
        end

      :note ->
        entry = Entry.new_note(attrs)
        :ok = Store.save_entry(state.project_path, run_id, entry)
        broadcast(state, Events.blackboard_entry_created(state.project_id, entry.id))
        {:reply, {:ok, entry}, state}
    end
  end

  @impl true
  def handle_call({:read, entry_id, opts}, _from, state) do
    result =
      case Store.load_entry(state.project_path, nil, entry_id) do
        {:ok, entry} ->
          {:ok, entry}

        {:error, :not_found} when state.run_id != nil ->
          Store.load_entry(state.project_path, state.run_id, entry_id)

        {:error, :not_found} ->
          {:error, :not_found}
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
    {run_id, result} =
      case Store.load_entry(state.project_path, nil, entry_id) do
        {:ok, entry} ->
          {nil, {:ok, entry}}

        {:error, :not_found} when state.run_id != nil ->
          {state.run_id, Store.load_entry(state.project_path, state.run_id, entry_id)}

        {:error, :not_found} ->
          {nil, {:error, :not_found}}
      end

    case result do
      {:ok, entry} ->
        updated = Entry.update(entry, changes, source)
        :ok = Store.save_entry(state.project_path, run_id, updated)
        broadcast(state, Events.blackboard_entry_updated(state.project_id, entry_id, summary))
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
    broadcast(state, Events.blackboard_run_promoted(state.project_id, run_id))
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
      |> Enum.reject(fn {_entry_id, subs} -> MapSet.size(subs) == 0 end)
      |> Map.new()

    # Cancel any pending nudge timer for this container
    case Map.get(state.nudge_timers, container_id) do
      nil -> :ok
      ref -> Process.cancel_timer(ref)
    end

    pending = Map.delete(state.pending_nudges, container_id)
    timers = Map.delete(state.nudge_timers, container_id)
    {:noreply, %{state | subscriptions: subscriptions, pending_nudges: pending, nudge_timers: timers}}
  end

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

  # Private helpers

  defp broadcast(state, event) do
    if state.pubsub do
      Phoenix.PubSub.broadcast(state.pubsub, "blackboard:#{state.project_id}", event)
    end
  end

  defp add_subscription(state, entry_id, container_id) do
    subs = Map.get(state.subscriptions, entry_id, MapSet.new())
    %{state | subscriptions: Map.put(state.subscriptions, entry_id, MapSet.put(subs, container_id))}
  end

  defp format_nudge_message(nudges) do
    updates =
      nudges
      |> Enum.map(fn n -> "- Entry '#{n.entry_id}' was modified: #{n.summary}" end)
      |> Enum.join("\n")

    "Blackboard update:\n#{updates}\n\nUse your blackboard_read tool to get the full update if relevant to your current work."
  end

  defp maybe_queue_nudges(state, entry_id, summary, source) do
    subscribers = Map.get(state.subscriptions, entry_id, MapSet.new())

    source_container =
      case String.split(source, ":", parts: 2) do
        ["agent", container_id] -> container_id
        _ -> nil
      end

    nudge = %{entry_id: entry_id, summary: summary, updated_at: DateTime.utc_now()}

    affected_containers =
      subscribers
      |> MapSet.delete(source_container)
      |> MapSet.to_list()

    state =
      Enum.reduce(affected_containers, state, fn container_id, acc ->
        existing = Map.get(acc.pending_nudges, container_id, [])
        %{acc | pending_nudges: Map.put(acc.pending_nudges, container_id, existing ++ [nudge])}
      end)

    Enum.reduce(affected_containers, state, fn container_id, acc ->
      schedule_nudge_delivery(acc, container_id)
    end)
  end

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
end
