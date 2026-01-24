defmodule Orchestrator.BeadsCoordinator do
  @moduledoc """
  Coordinates beads with worker spawning.
  Watches for bead changes via PubSub and spawns workers as needed.
  """

  use GenServer
  require Logger

  alias Orchestrator.{Bead, SandboxSupervisor}

  defstruct [:project_id, :codebase_path, :supervisor, :max_workers, :pubsub]

  @default_max_workers 3

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc """
  Computes how many workers should be spawned given current state.

  A bead is considered ready if it's pending with no blockers.
  """
  @spec compute_workers_to_spawn([Bead.t()], [map()], non_neg_integer()) :: non_neg_integer()
  def compute_workers_to_spawn(beads, current_workers, max_workers) do
    ready_count = Enum.count(beads, &Bead.ready?/1)
    running_workers = Enum.count(current_workers, &(&1.status == :running))

    needed = ready_count - running_workers
    min(max(needed, 0), max_workers - running_workers)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    project_id = Keyword.fetch!(opts, :project_id)
    codebase_path = Keyword.fetch!(opts, :codebase_path)
    supervisor = Keyword.fetch!(opts, :supervisor)
    pubsub = Keyword.get(opts, :pubsub)
    max_workers = Keyword.get(opts, :max_workers, @default_max_workers)

    # Subscribe to bead changes
    if pubsub do
      Phoenix.PubSub.subscribe(pubsub, "beads:#{project_id}")
    end

    state = %__MODULE__{
      project_id: project_id,
      codebase_path: codebase_path,
      supervisor: supervisor,
      max_workers: max_workers,
      pubsub: pubsub
    }

    {:ok, state}
  end

  @impl true
  def handle_info({:beads_changed, beads}, state) do
    spawn_needed_workers(beads, state)
    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private

  defp spawn_needed_workers(beads, state) do
    current_workers =
      SandboxSupervisor.list_containers(state.supervisor)
      |> Enum.filter(&(&1.type == :worker && &1.project_id == state.project_id))

    to_spawn = compute_workers_to_spawn(beads, current_workers, state.max_workers)

    ready_beads = Enum.filter(beads, &Bead.ready?/1)
    assigned_bead_ids = Enum.map(current_workers, & &1.current_bead) |> Enum.reject(&is_nil/1)
    unassigned_beads = Enum.reject(ready_beads, &(&1.id in assigned_bead_ids))

    unassigned_beads
    |> Enum.take(to_spawn)
    |> Enum.each(fn bead ->
      Logger.info("Spawning worker for bead #{bead.id}")

      SandboxSupervisor.spawn_worker(state.supervisor,
        project_id: state.project_id,
        codebase_path: state.codebase_path,
        bead_id: bead.id,
        bead_title: bead.title || bead.id,
        env: []
      )
    end)
  end
end
