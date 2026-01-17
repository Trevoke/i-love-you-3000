# apps/orchestrator_web/test/orchestrator_web/dag_test.exs
defmodule OrchestratorWeb.DAGTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.DAG

  @test_project_dir System.tmp_dir!() |> Path.join("orchestrator_dag_test_#{:rand.uniform(100_000)}")

  setup do
    File.mkdir_p!(Path.join(@test_project_dir, ".i-love-you-3000/skills"))
    on_exit(fn -> File.rm_rf!(@test_project_dir) end)
    :ok
  end

  describe "load/1" do
    test "returns default DAG when no dag.json exists" do
      dag = DAG.load(@test_project_dir)
      assert dag.nodes == []
      assert dag.edges == []
    end

    test "loads DAG from dag.json" do
      dag_content = %{
        "nodes" => [%{"id" => "test", "skill" => "test.md"}],
        "edges" => [%{"from" => "test", "to" => nil}]
      }
      dag_path = Path.join(@test_project_dir, ".i-love-you-3000/dag.json")
      File.write!(dag_path, Jason.encode!(dag_content))

      dag = DAG.load(@test_project_dir)
      assert length(dag.nodes) == 1
      assert hd(dag.nodes).id == "test"
    end
  end

  describe "save/2" do
    test "writes DAG to dag.json" do
      dag = %DAG{
        nodes: [%DAG.Node{id: "test", skill: "test.md", name: "Test", description: "A test"}],
        edges: [%DAG.Edge{from: "test", to: nil, fan_out: false, fan_in: false}]
      }

      :ok = DAG.save(@test_project_dir, dag)

      dag_path = Path.join(@test_project_dir, ".i-love-you-3000/dag.json")
      assert File.exists?(dag_path)

      loaded = DAG.load(@test_project_dir)
      assert length(loaded.nodes) == 1
    end
  end

  describe "list_items/1" do
    test "returns flat list with fan markers" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "a", skill: "a.md", name: "A", description: "First"},
          %DAG.Node{id: "b", skill: "b.md", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "a", to: "b", fan_out: true},
          %DAG.Edge{from: "b", to: nil, fan_in: true}
        ]
      }

      items = DAG.list_items(dag)
      assert length(items) == 4  # a, fan_out, b, fan_in
      assert Enum.at(items, 0).type == :skill
      assert Enum.at(items, 1).type == :fan_out
      assert Enum.at(items, 2).type == :skill
      assert Enum.at(items, 3).type == :fan_in
    end
  end

  describe "from_map/1" do
    test "parses node with agent_config and prompt" do
      json = ~s|{
        "nodes": [{
          "id": "intake",
          "name": "Intake",
          "description": "Gather requirements",
          "agent_config": "lead-default",
          "prompt": "Read the user request"
        }],
        "edges": []
      }|

      {:ok, data} = Jason.decode(json)
      dag = DAG.from_map(data)

      [node] = dag.nodes
      assert node.id == "intake"
      assert node.agent_config == "lead-default"
      assert node.prompt == "Read the user request"
    end

    test "handles missing agent_config and prompt gracefully" do
      json = ~s|{
        "nodes": [{"id": "old", "name": "Old", "skill": "old.md"}],
        "edges": []
      }|

      {:ok, data} = Jason.decode(json)
      dag = DAG.from_map(data)

      [node] = dag.nodes
      assert node.id == "old"
      assert node.agent_config == nil
      assert node.prompt == nil
    end
  end
end
