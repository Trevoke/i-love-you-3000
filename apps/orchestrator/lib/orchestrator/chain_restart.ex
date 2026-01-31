defmodule Orchestrator.ChainRestart do
  @moduledoc """
  Detects chain restart signals and creates new work unit chains.

  When a finish-branch unit completes with `%{"restart" => true}` in its
  output, this module creates a fresh 5-unit chain for the same bead and
  identifies the sibling cleanup-worktree unit to skip.

  Restart chains are numbered sequentially: r1, r2, r3, etc. The restart
  limit (default 3) prevents infinite restart loops.
  """

  alias Orchestrator.WorkUnit

  @chain_node_ids ~w(setup-worktree implement code-review finish-branch cleanup-worktree)
  @default_max_restarts 3

  @doc """
  Checks whether a completed unit's output signals a chain restart.

  ## Parameters

    - `output` -- the completed unit's output map
    - `completed_unit_id` -- the ID of the just-completed unit
    - `units` -- current `%{id => WorkUnit}` map
    - `dag` -- the loaded DAG template (reserved for future use)
    - `opts` -- keyword options:
      - `:max_restarts` -- maximum restart rounds allowed (default #{@default_max_restarts})

  ## Returns

    - `:no_restart` -- output has no restart signal or unit isn't a finish-branch
    - `{:restart, new_units_map, added_ids, skip_id}` -- fresh 5-unit chain
    - `:max_restarts_exceeded` -- restart limit reached
  """
  @spec maybe_restart(map(), String.t(), map(), term(), keyword()) ::
          :no_restart
          | {:restart, map(), [String.t()], String.t()}
          | :max_restarts_exceeded
  def maybe_restart(output, completed_unit_id, units, _dag, opts \\ []) do
    with true <- restart_requested?(output),
         {:ok, bead_prefix} <- extract_bead_prefix(completed_unit_id) do
      max_restarts = Keyword.get(opts, :max_restarts, @default_max_restarts)
      next_round = count_existing_restarts(bead_prefix, units) + 1

      if next_round > max_restarts do
        :max_restarts_exceeded
      else
        completed_unit = Map.get(units, completed_unit_id)
        build_restart_chain(bead_prefix, next_round, completed_unit_id, completed_unit)
      end
    else
      _ -> :no_restart
    end
  end

  # Returns true if the output map contains "restart" => true.
  defp restart_requested?(%{"restart" => true}), do: true
  defp restart_requested?(_), do: false

  # Extracts the bead prefix by stripping the known suffix.
  # Unit IDs look like:
  #   "bead-1-finish-branch"        (first attempt)
  #   "bead-1-r1-finish-branch"     (first restart)
  #   "my-bead-with-dashes-finish-branch"  (bead IDs with dashes)
  #
  # The suffix is always "-finish-branch". We only handle finish-branch units.
  defp extract_bead_prefix(unit_id) do
    suffix = "-finish-branch"

    if String.ends_with?(unit_id, suffix) do
      prefix = String.slice(unit_id, 0, byte_size(unit_id) - byte_size(suffix))
      {:ok, prefix}
    else
      :error
    end
  end

  # Counts existing restart rounds by looking for units like
  # "#{bead_prefix}-r1-setup-worktree", "#{bead_prefix}-r2-setup-worktree", etc.
  # We strip any existing round suffix from the prefix first to get the base bead ID,
  # then count from the base.
  defp count_existing_restarts(bead_prefix, units) do
    base_bead = strip_round_suffix(bead_prefix)

    units
    |> Map.keys()
    |> Enum.count(fn id ->
      Regex.match?(~r/^#{Regex.escape(base_bead)}-r\d+-setup-worktree$/, id)
    end)
  end

  # Strips "-rN" suffix from a bead prefix if present.
  # "bead-1-r1" -> "bead-1"
  # "bead-1" -> "bead-1"
  defp strip_round_suffix(prefix) do
    case Regex.run(~r/^(.+)-r\d+$/, prefix) do
      [_, base] -> base
      nil -> prefix
    end
  end

  # Builds a 5-unit restart chain and returns
  # {:restart, new_units_map, added_ids, skip_id}
  defp build_restart_chain(bead_prefix, round, completed_unit_id, completed_unit) do
    base_bead = strip_round_suffix(bead_prefix)
    new_prefix = "#{base_bead}-r#{round}"

    # Inherit bead data from the completed unit
    bead_data = extract_bead_data(completed_unit)
    parent = if completed_unit, do: completed_unit.parent, else: nil

    # The cleanup-worktree to skip belongs to the same chain as the completed unit
    skip_id = "#{bead_prefix}-cleanup-worktree"

    {added_ids, new_units} =
      @chain_node_ids
      |> Enum.with_index()
      |> Enum.map_reduce(%{}, fn {node_id, index}, acc ->
        child_id = "#{new_prefix}-#{node_id}"

        blocked_by =
          if index == 0 do
            [completed_unit_id]
          else
            prev_node_id = Enum.at(@chain_node_ids, index - 1)
            ["#{new_prefix}-#{prev_node_id}"]
          end

        data = Map.put(bead_data, "agent_config", node_id)

        unit = %WorkUnit{
          id: child_id,
          title: node_id,
          type: :implement,
          parent: parent,
          blocked_by: blocked_by,
          data: data,
          status: :pending
        }

        {child_id, Map.put(acc, child_id, unit)}
      end)

    {:restart, new_units, added_ids, skip_id}
  end

  # Extracts bead-related data from a completed unit to pass to the restart chain.
  defp extract_bead_data(nil), do: %{}

  defp extract_bead_data(%WorkUnit{data: data}) do
    data
    |> Map.take(["bead_id", "bead_title", "bead_description"])
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
