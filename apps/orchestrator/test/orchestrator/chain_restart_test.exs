defmodule Orchestrator.ChainRestartTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{ChainRestart, WorkUnit}

  describe "maybe_restart/4" do
    test "returns :no_restart when output has no restart signal" do
      output = %{"merged" => true}
      assert :no_restart = ChainRestart.maybe_restart(output, "bead-1-finish-branch", %{}, nil)
    end

    test "returns :no_restart for non-finish-branch units" do
      output = %{"restart" => true}
      assert :no_restart = ChainRestart.maybe_restart(output, "bead-1-implement", %{}, nil)
    end

    test "creates 5-unit restart chain when restart: true" do
      output = %{"merged" => false, "restart" => true}
      units = build_completed_chain("bead-1")

      {:restart, new_units, added_ids, skip_id} =
        ChainRestart.maybe_restart(output, "bead-1-finish-branch", units, nil)

      assert length(added_ids) == 5
      assert "bead-1-r1-setup-worktree" in added_ids
      assert "bead-1-r1-implement" in added_ids
      assert "bead-1-r1-code-review" in added_ids
      assert "bead-1-r1-finish-branch" in added_ids
      assert "bead-1-r1-cleanup-worktree" in added_ids

      # First unit blocked by the completed finish-branch
      r1_setup = new_units["bead-1-r1-setup-worktree"]
      assert r1_setup.blocked_by == ["bead-1-finish-branch"]

      # Chain is sequential
      r1_impl = new_units["bead-1-r1-implement"]
      assert r1_impl.blocked_by == ["bead-1-r1-setup-worktree"]

      r1_review = new_units["bead-1-r1-code-review"]
      assert r1_review.blocked_by == ["bead-1-r1-implement"]

      r1_finish = new_units["bead-1-r1-finish-branch"]
      assert r1_finish.blocked_by == ["bead-1-r1-code-review"]

      r1_cleanup = new_units["bead-1-r1-cleanup-worktree"]
      assert r1_cleanup.blocked_by == ["bead-1-r1-finish-branch"]

      # Skip ID points to original cleanup
      assert skip_id == "bead-1-cleanup-worktree"

      # All inherit parent from original
      assert r1_setup.parent == "setup-worktree"
    end

    test "increments restart counter (r1, r2)" do
      output = %{"merged" => false, "restart" => true}
      units = build_completed_chain("bead-1")

      # First restart
      {:restart, r1_units, _, _} =
        ChainRestart.maybe_restart(output, "bead-1-finish-branch", units, nil)

      # Merge r1 units into state
      merged = Map.merge(units, r1_units)
      # Complete the r1 chain up to finish-branch
      merged = put_in(merged["bead-1-r1-finish-branch"].status, :completed)

      # Second restart
      {:restart, _r2_units, r2_ids, skip_id} =
        ChainRestart.maybe_restart(output, "bead-1-r1-finish-branch", merged, nil)

      assert "bead-1-r2-setup-worktree" in r2_ids
      assert skip_id == "bead-1-r1-cleanup-worktree"
    end

    test "returns :max_restarts_exceeded after limit" do
      output = %{"merged" => false, "restart" => true}
      units = build_chain_with_restarts("bead-1", 3)

      assert :max_restarts_exceeded =
               ChainRestart.maybe_restart(
                 output,
                 "bead-1-r3-finish-branch",
                 units,
                 nil,
                 max_restarts: 3
               )
    end

    test "preserves bead data in restart chain" do
      output = %{"merged" => false, "restart" => true}
      units = build_completed_chain("bead-1")

      {:restart, new_units, _, _} =
        ChainRestart.maybe_restart(output, "bead-1-finish-branch", units, nil)

      r1_setup = new_units["bead-1-r1-setup-worktree"]
      assert r1_setup.data["bead_id"] == "bead-1"
      assert r1_setup.data["bead_title"] == "Test bead"
    end
  end

  # Helpers

  defp build_completed_chain(bead_id) do
    nodes = ~w(setup-worktree implement code-review finish-branch cleanup-worktree)

    bead_data = %{
      "bead_id" => bead_id,
      "bead_title" => "Test bead",
      "bead_description" => "Test"
    }

    nodes
    |> Enum.with_index()
    |> Enum.map(fn {node, idx} ->
      id = "#{bead_id}-#{node}"
      status = if node == "cleanup-worktree", do: :pending, else: :completed

      unit = %WorkUnit{
        id: id,
        title: node,
        type: :implement,
        parent: "setup-worktree",
        blocked_by:
          if(idx == 0,
            do: ["create-beads"],
            else: ["#{bead_id}-#{Enum.at(nodes, idx - 1)}"]
          ),
        data: Map.merge(bead_data, %{"agent_config" => node}),
        status: status
      }

      {id, unit}
    end)
    |> Map.new()
  end

  defp build_chain_with_restarts(bead_id, count) do
    base = build_completed_chain(bead_id)

    Enum.reduce(1..count, base, fn round, acc ->
      nodes = ~w(setup-worktree implement code-review finish-branch cleanup-worktree)
      prefix = "#{bead_id}-r#{round}"

      round_units =
        nodes
        |> Enum.with_index()
        |> Enum.map(fn {node, idx} ->
          id = "#{prefix}-#{node}"

          unit = %WorkUnit{
            id: id,
            title: node,
            type: :implement,
            parent: "setup-worktree",
            blocked_by:
              if(idx == 0,
                do: ["#{bead_id}-finish-branch"],
                else: ["#{prefix}-#{Enum.at(nodes, idx - 1)}"]
              ),
            data: %{
              "bead_id" => bead_id,
              "bead_title" => "Test bead",
              "agent_config" => node
            },
            status: :completed
          }

          {id, unit}
        end)
        |> Map.new()

      Map.merge(acc, round_units)
    end)
  end
end
