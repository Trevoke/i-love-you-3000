defmodule Orchestrator.WorkTree do
  @moduledoc """
  Operations on a tree of work units.

  A work tree is a flat map of `%{id => WorkUnit}`. Tree structure
  is encoded via the `parent` field. DAG ordering is encoded via `blocked_by`.
  """

  alias Orchestrator.WorkUnit

  @type units :: %{String.t() => WorkUnit.t()}

  @doc "Returns all units that are ready to execute (pending, unblocked, not a parent grouping)."
  @spec ready_units(units()) :: [WorkUnit.t()]
  def ready_units(units) do
    parent_ids = parent_ids(units)

    units
    |> Map.values()
    |> Enum.filter(fn unit ->
      unit.id not in parent_ids and WorkUnit.ready?(unit, units)
    end)
  end

  @doc "Returns ready units, respecting per-parent concurrency limits."
  @spec ready_units(units(), map()) :: [WorkUnit.t()]
  def ready_units(units, concurrency_limits) when map_size(concurrency_limits) == 0 do
    ready_units(units)
  end

  def ready_units(units, concurrency_limits) do
    all_ready = ready_units(units)

    # Group ready units by parent
    {parented, unparented} = Enum.split_with(all_ready, & &1.parent != nil)
    by_parent = Enum.group_by(parented, & &1.parent)

    # For each parent with a concurrency limit, cap the ready count
    capped =
      Enum.flat_map(by_parent, fn {parent_id, ready_children} ->
        case Map.get(concurrency_limits, parent_id) do
          nil ->
            ready_children

          max_conc ->
            # Count currently running children of this parent
            running_count =
              units
              |> Map.values()
              |> Enum.count(fn u -> u.parent == parent_id and u.status == :running end)

            slots = max(max_conc - running_count, 0)
            Enum.take(ready_children, slots)
        end
      end)

    unparented ++ capped
  end

  @doc "Returns IDs of parents whose children are all in terminal status."
  @spec completed_parents(units()) :: [String.t()]
  def completed_parents(units) do
    parent_ids(units)
    |> Enum.filter(fn pid -> WorkUnit.parent_complete?(pid, units) end)
  end

  @doc "Returns true when every unit in the tree has terminal status."
  @spec root_complete?(units()) :: boolean()
  def root_complete?(units) do
    units
    |> Map.values()
    |> Enum.all?(fn unit -> unit.status in [:completed, :failed] end)
  end

  @doc "Returns output maps for leaf units (units with no children)."
  @spec leaf_outputs(units()) :: %{String.t() => map()}
  def leaf_outputs(units) do
    pids = parent_ids(units)

    units
    |> Map.values()
    |> Enum.reject(fn unit -> unit.id in pids end)
    |> Enum.filter(fn unit -> unit.output != nil end)
    |> Map.new(fn unit -> {unit.id, unit.output} end)
  end

  @doc "Returns counts by status."
  @spec stats(units()) :: %{
          total: integer(),
          pending: integer(),
          running: integer(),
          completed: integer(),
          failed: integer()
        }
  def stats(units) do
    initial = %{total: 0, pending: 0, running: 0, completed: 0, failed: 0}

    units
    |> Map.values()
    |> Enum.reduce(initial, fn unit, acc ->
      acc
      |> Map.update!(:total, &(&1 + 1))
      |> Map.update!(unit.status, &(&1 + 1))
    end)
  end

  # Returns the set of IDs that have at least one child.
  defp parent_ids(units) do
    units
    |> Map.values()
    |> Enum.map(& &1.parent)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> MapSet.new()
  end
end
