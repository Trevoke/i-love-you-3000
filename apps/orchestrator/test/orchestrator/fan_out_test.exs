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
