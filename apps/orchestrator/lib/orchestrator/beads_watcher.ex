defmodule Orchestrator.BeadsWatcher do
  @moduledoc """
  Watches a project's .beads/ directory for changes and maintains
  current bead state.
  """

  use GenServer
  require Logger

  alias Orchestrator.Bead

  defstruct [:project_id, :beads_dir, :watcher_pid, :pubsub, beads: %{}]

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Returns all beads for this project.
  """
  @spec get_beads(GenServer.server()) :: [Bead.t()]
  def get_beads(server) do
    GenServer.call(server, :get_beads)
  end

  @doc """
  Returns beads that are ready to be worked on.
  """
  @spec get_ready_beads(GenServer.server()) :: [Bead.t()]
  def get_ready_beads(server) do
    GenServer.call(server, :get_ready_beads)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    beads_dir = Keyword.fetch!(opts, :beads_dir)
    pubsub = Keyword.get(opts, :pubsub)

    state = %__MODULE__{
      project_id: project_id,
      beads_dir: beads_dir,
      pubsub: pubsub
    }

    # Start file watcher
    {:ok, watcher_pid} = FileSystem.start_link(dirs: [beads_dir])
    Process.link(watcher_pid)
    FileSystem.subscribe(watcher_pid)

    state = %{state | watcher_pid: watcher_pid}

    # Initial load
    state = load_beads(state)

    {:ok, state}
  end

  @impl true
  def handle_call(:get_beads, _from, state) do
    beads = Map.values(state.beads)
    {:reply, beads, state}
  end

  @impl true
  def handle_call(:get_ready_beads, _from, state) do
    ready =
      state.beads
      |> Map.values()
      |> Enum.filter(&Bead.ready?/1)

    {:reply, ready, state}
  end

  @impl true
  def handle_info({:file_event, _watcher_pid, {path, _events}}, state) do
    if String.ends_with?(path, ".jsonl") do
      state = load_beads(state)
      broadcast_beads_changed(state)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:file_event, _watcher_pid, :stop}, state) do
    {:noreply, state}
  end

  # Private functions

  defp load_beads(state) do
    beads_file = Path.join(state.beads_dir, "issues.jsonl")

    beads =
      case File.read(beads_file) do
        {:ok, content} ->
          content
          |> String.split("\n", trim: true)
          |> Enum.reduce(%{}, fn line, acc ->
            case Jason.decode(line) do
              {:ok, json} ->
                case Bead.from_json(json) do
                  {:ok, bead} -> Map.put(acc, bead.id, bead)
                  {:error, _} -> acc
                end

              {:error, _} ->
                acc
            end
          end)

        {:error, _} ->
          %{}
      end

    %{state | beads: beads}
  end

  defp broadcast_beads_changed(state) do
    if state.pubsub do
      Phoenix.PubSub.broadcast(
        state.pubsub,
        "beads:#{state.project_id}",
        {:beads_changed, state.beads}
      )
    end
  end
end
