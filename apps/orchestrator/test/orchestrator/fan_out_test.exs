defmodule Orchestrator.FanOutTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{DAG, DAG.Node, DAG.Edge, FanOut, WorkUnit}

  defp make_unit(id, opts \\ []) do
    %WorkUnit{
      id: id,
      title: opts[:title] || id,
      type: opts[:type] || :implement,
      parent: opts[:parent],
      blocked_by: opts[:blocked_by] || [],
      data: opts[:data] || %{},
      status: opts[:status] || :pending,
      output: opts[:output]
    }
  end

  defp units_map(units), do: Map.new(units, &{&1.id, &1})

  defp multi_node_dag do
    %DAG{
      nodes: [
        %Node{id: "create-beads", name: "Create Beads", produces_work: true},
        %Node{id: "worker", name: "Worker", agent_config: %{"model" => "opus"}},
        %Node{id: "code-review", name: "Code Review", agent_config: %{"model" => "sonnet"}},
        %Node{id: "finish", name: "Finish"}
      ],
      edges: [
        %Edge{from: "create-beads", to: "worker", fan_out: true},
        %Edge{from: "worker", to: "code-review"},
        %Edge{from: "code-review", to: "finish", fan_in: true},
        %Edge{from: "finish", to: nil}
      ]
    }
  end

  defp single_node_dag do
    %DAG{
      nodes: [
        %Node{id: "create-beads", name: "Create Beads", produces_work: true},
        %Node{id: "worker", name: "Worker", agent_config: %{"model" => "opus"}},
        %Node{id: "finish", name: "Finish"}
      ],
      edges: [
        %Edge{from: "create-beads", to: "worker", fan_out: true},
        %Edge{from: "worker", to: "finish", fan_in: true},
        %Edge{from: "finish", to: nil}
      ]
    }
  end

  describe "expand/4 multi-node chain" do
    test "creates per-bead child chains and rewires blocking" do
      dag = multi_node_dag()

      units = units_map([
        make_unit("create-beads", status: :completed, output: %{}),
        make_unit("worker", blocked_by: ["create-beads"]),
        make_unit("code-review", blocked_by: ["worker"]),
        make_unit("finish", blocked_by: ["code-review"])
      ])

      beads = [
        %{"id" => "bead-1", "title" => "Auth"},
        %{"id" => "bead-2", "title" => "Payments"}
      ]

      assert {:ok, updated, added_ids} = FanOut.expand(units, dag, "create-beads", beads)

      # 2 beads x 2 chain nodes = 4 children
      assert length(added_ids) == 4
      assert Enum.sort(added_ids) == Enum.sort(["bead-1-worker", "bead-1-code-review", "bead-2-worker", "bead-2-code-review"])

      # Entry node (worker) becomes parent grouping -- stays in map
      assert Map.has_key?(updated, "worker")

      # Intermediate placeholder (code-review) is removed
      refute Map.has_key?(updated, "code-review")

      # Each bead-N-worker is blocked by create-beads, parented to worker
      for bead_id <- ["bead-1", "bead-2"] do
        w = updated["#{bead_id}-worker"]
        assert w.blocked_by == ["create-beads"]
        assert w.parent == "worker"
        assert w.status == :pending

        cr = updated["#{bead_id}-code-review"]
        assert cr.blocked_by == ["#{bead_id}-worker"]
        assert cr.parent == "worker"
        assert cr.status == :pending
      end

      # Node after fan-in (finish) is now blocked by the parent (worker)
      assert updated["finish"].blocked_by == ["worker"]
    end
  end

  describe "expand/4 bead data injection" do
    test "child units carry bead_id, bead_title, and bead_description in data" do
      dag = multi_node_dag()

      units = units_map([
        make_unit("create-beads", status: :completed),
        make_unit("worker", blocked_by: ["create-beads"]),
        make_unit("code-review", blocked_by: ["worker"]),
        make_unit("finish", blocked_by: ["code-review"])
      ])

      beads = [
        %{"id" => "bead-1", "title" => "Auth", "description" => "Add auth flow"}
      ]

      {:ok, updated, _added} = FanOut.expand(units, dag, "create-beads", beads)

      w = updated["bead-1-worker"]
      assert w.data["bead_id"] == "bead-1"
      assert w.data["bead_title"] == "Auth"
      assert w.data["bead_description"] == "Add auth flow"

      cr = updated["bead-1-code-review"]
      assert cr.data["bead_id"] == "bead-1"
      assert cr.data["bead_title"] == "Auth"
      assert cr.data["bead_description"] == "Add auth flow"
    end
  end

  describe "expand/4 single-node fan-out group" do
    test "one node between fan-out and fan-in produces one child per bead" do
      dag = single_node_dag()

      units = units_map([
        make_unit("create-beads", status: :completed),
        make_unit("worker", blocked_by: ["create-beads"]),
        make_unit("finish", blocked_by: ["worker"])
      ])

      beads = [
        %{"id" => "bead-1", "title" => "A"},
        %{"id" => "bead-2", "title" => "B"},
        %{"id" => "bead-3", "title" => "C"}
      ]

      {:ok, updated, added_ids} = FanOut.expand(units, dag, "create-beads", beads)

      # 3 beads x 1 chain node = 3 children
      assert length(added_ids) == 3
      assert Enum.sort(added_ids) == Enum.sort(["bead-1-worker", "bead-2-worker", "bead-3-worker"])

      # Each child blocked by source, parented to entry node
      for bead_id <- ["bead-1", "bead-2", "bead-3"] do
        child = updated["#{bead_id}-worker"]
        assert child.blocked_by == ["create-beads"]
        assert child.parent == "worker"
      end

      # finish blocked by parent
      assert updated["finish"].blocked_by == ["worker"]
    end
  end

  describe "expand/4 with 5-node chain" do
    test "creates per-bead chains with 5 nodes each" do
      dag = %DAG{
        nodes: [
          %Node{id: "source", name: "Source", produces_work: true},
          %Node{id: "setup-worktree", name: "Setup Worktree", agent_config: "setup-worktree"},
          %Node{id: "implement", name: "Implement", agent_config: "implement"},
          %Node{id: "code-review", name: "Code Review", agent_config: "code-review"},
          %Node{id: "finish-branch", name: "Finish Branch", agent_config: "finish-branch"},
          %Node{id: "cleanup-worktree", name: "Cleanup", agent_config: "cleanup-worktree"},
          %Node{id: "done", name: "Done"}
        ],
        edges: [
          %Edge{from: "source", to: "setup-worktree", fan_out: true},
          %Edge{from: "setup-worktree", to: "implement"},
          %Edge{from: "implement", to: "code-review"},
          %Edge{from: "code-review", to: "finish-branch"},
          %Edge{from: "finish-branch", to: "cleanup-worktree"},
          %Edge{from: "cleanup-worktree", to: "done", fan_in: true}
        ]
      }

      units = units_map([
        make_unit("source", status: :completed),
        make_unit("setup-worktree", blocked_by: ["source"]),
        make_unit("implement", blocked_by: ["setup-worktree"]),
        make_unit("code-review", blocked_by: ["implement"]),
        make_unit("finish-branch", blocked_by: ["code-review"]),
        make_unit("cleanup-worktree", blocked_by: ["finish-branch"]),
        make_unit("done", blocked_by: ["cleanup-worktree"])
      ])

      beads = [
        %{"id" => "bead-1", "title" => "Auth", "description" => "Add auth"},
        %{"id" => "bead-2", "title" => "API", "description" => "Add API"}
      ]

      {:ok, updated, added_ids} = FanOut.expand(units, dag, "source", beads)

      # 5 nodes per bead x 2 beads = 10 child units
      assert length(added_ids) == 10

      # Verify chain order for bead-1
      b1_setup = updated["bead-1-setup-worktree"]
      b1_impl = updated["bead-1-implement"]
      b1_review = updated["bead-1-code-review"]
      b1_finish = updated["bead-1-finish-branch"]
      b1_cleanup = updated["bead-1-cleanup-worktree"]

      assert b1_setup.blocked_by == ["source"]
      assert b1_impl.blocked_by == ["bead-1-setup-worktree"]
      assert b1_review.blocked_by == ["bead-1-implement"]
      assert b1_finish.blocked_by == ["bead-1-code-review"]
      assert b1_cleanup.blocked_by == ["bead-1-finish-branch"]

      # All parented to entry node
      assert b1_setup.parent == "setup-worktree"
      assert b1_impl.parent == "setup-worktree"
      assert b1_review.parent == "setup-worktree"
      assert b1_finish.parent == "setup-worktree"
      assert b1_cleanup.parent == "setup-worktree"

      # Verify chain order for bead-2
      b2_setup = updated["bead-2-setup-worktree"]
      b2_impl = updated["bead-2-implement"]
      b2_review = updated["bead-2-code-review"]
      b2_finish = updated["bead-2-finish-branch"]
      b2_cleanup = updated["bead-2-cleanup-worktree"]

      assert b2_setup.blocked_by == ["source"]
      assert b2_impl.blocked_by == ["bead-2-setup-worktree"]
      assert b2_review.blocked_by == ["bead-2-implement"]
      assert b2_finish.blocked_by == ["bead-2-code-review"]
      assert b2_cleanup.blocked_by == ["bead-2-finish-branch"]

      # All parented to entry node
      assert b2_setup.parent == "setup-worktree"
      assert b2_cleanup.parent == "setup-worktree"

      # Intermediate placeholders removed, entry node kept
      assert Map.has_key?(updated, "setup-worktree")
      refute Map.has_key?(updated, "implement")
      refute Map.has_key?(updated, "code-review")
      refute Map.has_key?(updated, "finish-branch")
      refute Map.has_key?(updated, "cleanup-worktree")

      # Fan-in target rewired to entry node
      assert updated["done"].blocked_by == ["setup-worktree"]
    end
  end

  describe "expand/4 agent_config propagation" do
    test "child units carry agent_config from corresponding DAG node" do
      dag = multi_node_dag()

      units = units_map([
        make_unit("create-beads", status: :completed),
        make_unit("worker", blocked_by: ["create-beads"]),
        make_unit("code-review", blocked_by: ["worker"]),
        make_unit("finish", blocked_by: ["code-review"])
      ])

      beads = [%{"id" => "bead-1", "title" => "Auth"}]

      {:ok, updated, _added} = FanOut.expand(units, dag, "create-beads", beads)

      w = updated["bead-1-worker"]
      assert w.data["agent_config"] == %{"model" => "opus"}

      cr = updated["bead-1-code-review"]
      assert cr.data["agent_config"] == %{"model" => "sonnet"}
    end
  end
end
