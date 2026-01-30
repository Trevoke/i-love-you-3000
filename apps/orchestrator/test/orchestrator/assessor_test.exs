defmodule Orchestrator.AssessorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.{Assessor, DAG}
  alias Orchestrator.DAG.{Node, Edge}

  describe "detect_followup_request/1" do
    test "detects needs_followup in output" do
      output = %{
        "result" => "done",
        "needs_followup" => [
          %{"id" => "fix-edge-case", "title" => "Fix edge case in auth"}
        ]
      }

      assert {:followup, items} = Assessor.detect_followup_request(output)
      assert length(items) == 1
    end

    test "returns nil when no followup needed" do
      output = %{"result" => "done"}
      assert nil == Assessor.detect_followup_request(output)
    end

    test "returns nil for empty followup list" do
      output = %{"needs_followup" => []}
      assert nil == Assessor.detect_followup_request(output)
    end
  end

  describe "create_assessor_unit/3" do
    test "creates assessor unit as child of fan-out parent" do
      unit = Assessor.create_assessor_unit("worker", "bead-1-finish", [
        %{"id" => "fix-1", "title" => "Fix edge case"}
      ])

      assert unit.id == "assessor-bead-1-finish"
      assert unit.parent == "worker"
      assert unit.type == :assess
      assert unit.blocked_by == ["bead-1-finish"]
      assert unit.data["followup_items"] != nil
      assert unit.data["agent_config"] == "assessor"
      assert unit.data["requesting_unit"] == "bead-1-finish"
    end
  end

  describe "create_followup_chains/4" do
    test "creates new bead chains from assessor output" do
      dag = %DAG{
        nodes: [
          %Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %Node{id: "code-review", name: "Code Review", agent_config: "review-agent"}
        ],
        edges: [
          %Edge{from: "worker", to: "code-review"},
          %Edge{from: "code-review", to: nil, fan_in: true}
        ]
      }

      approved_items = [
        %{"id" => "fix-edge", "title" => "Fix edge case"}
      ]

      {new_units, added_ids} = Assessor.create_followup_chains(
        "worker", "assessor-bead-1", dag, approved_items
      )

      assert length(added_ids) == 2
      assert Map.has_key?(new_units, "fix-edge-worker")
      assert new_units["fix-edge-worker"].parent == "worker"
      assert new_units["fix-edge-worker"].blocked_by == ["assessor-bead-1"]
      assert new_units["fix-edge-worker"].data["from_assessor"] == true

      assert Map.has_key?(new_units, "fix-edge-code-review")
      assert new_units["fix-edge-code-review"].blocked_by == ["fix-edge-worker"]
      assert new_units["fix-edge-code-review"].data["from_assessor"] == true
    end

    test "multiple approved items create separate chains" do
      dag = %DAG{
        nodes: [
          %Node{id: "worker", name: "Worker", agent_config: "dev-agent"}
        ],
        edges: [
          %Edge{from: "worker", to: nil, fan_in: true}
        ]
      }

      approved_items = [
        %{"id" => "fix-a", "title" => "Fix A"},
        %{"id" => "fix-b", "title" => "Fix B"}
      ]

      {new_units, added_ids} = Assessor.create_followup_chains(
        "worker", "assessor-1", dag, approved_items
      )

      assert length(added_ids) == 2
      assert Map.has_key?(new_units, "fix-a-worker")
      assert Map.has_key?(new_units, "fix-b-worker")
    end
  end
end
