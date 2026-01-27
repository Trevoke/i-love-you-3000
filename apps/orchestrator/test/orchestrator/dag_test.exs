# apps/orchestrator/test/orchestrator/dag_test.exs
defmodule Orchestrator.DAGTest do
  use ExUnit.Case, async: true

  alias Orchestrator.DAG

  @test_project_dir System.tmp_dir!()
                    |> Path.join("orchestrator_dag_test_#{:rand.uniform(100_000)}")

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
        nodes: [%DAG.Node{id: "test", name: "Test", description: "A test"}],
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
          %DAG.Node{id: "a", name: "A", description: "First"},
          %DAG.Node{id: "b", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "a", to: "b", fan_out: true},
          %DAG.Edge{from: "b", to: nil, fan_in: true}
        ]
      }

      items = DAG.list_items(dag)
      # a, fan_out, b, fan_in
      assert length(items) == 4
      assert Enum.at(items, 0).type == :node
      assert Enum.at(items, 1).type == :fan_out
      assert Enum.at(items, 2).type == :node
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

  describe "reorder round-trip" do
    @tag :tmp_dir
    test "reordering nodes and saving persists new order", %{tmp_dir: tmp_dir} do
      # Create initial DAG with order: a -> b -> c
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "node-a", name: "A", description: "First"},
          %DAG.Node{id: "node-b", name: "B", description: "Second"},
          %DAG.Node{id: "node-c", name: "C", description: "Third"}
        ],
        edges: [
          %DAG.Edge{from: "node-a", to: "node-b"},
          %DAG.Edge{from: "node-b", to: "node-c"},
          %DAG.Edge{from: "node-c", to: nil}
        ]
      }

      DAG.save(tmp_dir, dag)

      # Simulate reorder: new order is c -> a -> b
      new_node_order = ["node-c", "node-a", "node-b"]

      # Rebuild edges based on new order (this is what DAGEditor does)
      new_edges =
        new_node_order
        |> Enum.chunk_every(2, 1, [nil])
        |> Enum.map(fn [from, to] ->
          %DAG.Edge{from: from, to: to}
        end)

      reordered_dag = %{dag | edges: new_edges}
      DAG.save(tmp_dir, reordered_dag)

      # Load and verify
      loaded = DAG.load(tmp_dir)
      items = DAG.list_items(loaded)
      node_ids = items |> Enum.filter(&(&1.type == :node)) |> Enum.map(& &1.id)

      assert node_ids == ["node-c", "node-a", "node-b"]
    end

    @tag :tmp_dir
    test "reorder preserves fan_out/fan_in flags on nodes", %{tmp_dir: tmp_dir} do
      # DAG with fan markers
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "node-a", name: "A", description: "First"},
          %DAG.Node{id: "node-b", name: "B", description: "Second"},
          %DAG.Node{id: "node-c", name: "C", description: "Third"}
        ],
        edges: [
          %DAG.Edge{from: "node-a", to: "node-b", fan_out: true},
          %DAG.Edge{from: "node-b", to: "node-c", fan_in: true},
          %DAG.Edge{from: "node-c", to: nil}
        ]
      }

      DAG.save(tmp_dir, dag)

      # Reorder to: a -> c -> b (swap b and c)
      new_node_order = ["node-a", "node-c", "node-b"]

      # Build sets of which nodes had fan_out/fan_in (this is what DAGEditor does)
      old_fan_outs = MapSet.new(dag.edges |> Enum.filter(& &1.fan_out) |> Enum.map(& &1.from))
      old_fan_ins = MapSet.new(dag.edges |> Enum.filter(& &1.fan_in) |> Enum.map(& &1.from))

      new_edges =
        new_node_order
        |> Enum.chunk_every(2, 1, [nil])
        |> Enum.map(fn [from, to] ->
          %DAG.Edge{
            from: from,
            to: to,
            fan_out: from in old_fan_outs,
            fan_in: from in old_fan_ins
          }
        end)

      reordered_dag = %{dag | edges: new_edges}
      DAG.save(tmp_dir, reordered_dag)

      # Load and verify fan markers preserved
      loaded = DAG.load(tmp_dir)

      # node-a should still have fan_out
      edge_a = Enum.find(loaded.edges, &(&1.from == "node-a"))
      assert edge_a.fan_out == true
      assert edge_a.fan_in == false

      # node-b should still have fan_in
      edge_b = Enum.find(loaded.edges, &(&1.from == "node-b"))
      assert edge_b.fan_in == true
      assert edge_b.fan_out == false
    end

    @tag :tmp_dir
    test "fan markers are filtered from reorder ids", %{tmp_dir: tmp_dir} do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "node-a", name: "A", description: "First"},
          %DAG.Node{id: "node-b", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "node-a", to: "node-b", fan_out: true},
          %DAG.Edge{from: "node-b", to: nil}
        ]
      }

      DAG.save(tmp_dir, dag)

      # Simulate drag list with fan markers (as received from JS)
      ids_with_fan_markers = ["node-b", "fan_out_node-a", "node-a"]

      # Filter out fan markers (this is what DAGEditor does)
      node_ids = Enum.filter(ids_with_fan_markers, &(!String.starts_with?(&1, "fan_")))

      assert node_ids == ["node-b", "node-a"]
    end

    @tag :tmp_dir
    test "removing fan_out marker clears the flag", %{tmp_dir: tmp_dir} do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "node-a", name: "A", description: "First"},
          %DAG.Node{id: "node-b", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "node-a", to: "node-b", fan_out: true},
          %DAG.Edge{from: "node-b", to: nil}
        ]
      }

      DAG.save(tmp_dir, dag)

      # Simulate removing fan_out marker (as DAGEditor delete_item does)
      fan_marker_id = "fan_out_node-a"
      node_id = String.replace_prefix(fan_marker_id, "fan_out_", "")

      edges =
        Enum.map(dag.edges, fn edge ->
          if edge.from == node_id, do: %{edge | fan_out: false}, else: edge
        end)

      updated_dag = %{dag | edges: edges}
      DAG.save(tmp_dir, updated_dag)

      # Verify fan_out was cleared
      loaded = DAG.load(tmp_dir)
      edge_a = Enum.find(loaded.edges, &(&1.from == "node-a"))
      assert edge_a.fan_out == false

      # Verify list_items no longer includes fan marker
      items = DAG.list_items(loaded)
      fan_items = Enum.filter(items, &(&1.type == :fan_out))
      assert fan_items == []
    end

    @tag :tmp_dir
    test "removing fan_in marker clears the flag", %{tmp_dir: tmp_dir} do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "node-a", name: "A", description: "First"},
          %DAG.Node{id: "node-b", name: "B", description: "Second"}
        ],
        edges: [
          %DAG.Edge{from: "node-a", to: "node-b", fan_in: true},
          %DAG.Edge{from: "node-b", to: nil}
        ]
      }

      DAG.save(tmp_dir, dag)

      # Simulate removing fan_in marker
      fan_marker_id = "fan_in_node-a"
      node_id = String.replace_prefix(fan_marker_id, "fan_in_", "")

      edges =
        Enum.map(dag.edges, fn edge ->
          if edge.from == node_id, do: %{edge | fan_in: false}, else: edge
        end)

      updated_dag = %{dag | edges: edges}
      DAG.save(tmp_dir, updated_dag)

      # Verify fan_in was cleared
      loaded = DAG.load(tmp_dir)
      edge_a = Enum.find(loaded.edges, &(&1.from == "node-a"))
      assert edge_a.fan_in == false

      # Verify list_items no longer includes fan marker
      items = DAG.list_items(loaded)
      fan_items = Enum.filter(items, &(&1.type == :fan_in))
      assert fan_items == []
    end
  end

  describe "parallel groups" do
    test "parses produces_work flag on nodes" do
      json = ~s|{
        "nodes": [
          {"id": "create-beads", "agent_config": "create-beads", "produces_work": true}
        ],
        "edges": []
      }|

      dag = DAG.from_json(json)
      node = hd(dag.nodes)

      assert node.produces_work == true
    end

    test "parses parallel_group field on nodes" do
      json = ~s|{
        "nodes": [
          {"id": "worker", "agent_config": "worker", "parallel_group": "bead-processing"}
        ],
        "edges": []
      }|

      dag = DAG.from_json(json)
      node = hd(dag.nodes)

      assert node.parallel_group == "bead-processing"
    end

    test "parses parallel_groups section" do
      json = ~s|{
        "nodes": [],
        "edges": [],
        "parallel_groups": {
          "bead-processing": {
            "max_concurrency": 3,
            "entry_node": "worker",
            "exit_node": "finish-dev"
          }
        }
      }|

      dag = DAG.from_json(json)

      assert map_size(dag.parallel_groups) == 1
      group = dag.parallel_groups["bead-processing"]
      assert group.max_concurrency == 3
      assert group.entry_node == "worker"
      assert group.exit_node == "finish-dev"
    end

    test "roundtrips parallel group config through save/load" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create", agent_config: "create", produces_work: true},
          %DAG.Node{id: "worker", agent_config: "worker", parallel_group: "pg1"}
        ],
        edges: [%DAG.Edge{from: "create", to: "worker"}],
        parallel_groups: %{
          "pg1" => %DAG.ParallelGroupConfig{
            max_concurrency: 2,
            entry_node: "worker",
            exit_node: "worker"
          }
        }
      }

      project_dir = System.tmp_dir!() |> Path.join("dag_pg_test_#{:rand.uniform(100_000)}")
      File.mkdir_p!(Path.join(project_dir, ".i-love-you-3000"))

      :ok = DAG.save(project_dir, dag)
      loaded = DAG.load(project_dir)

      assert loaded.parallel_groups["pg1"].max_concurrency == 2
      assert hd(loaded.nodes).produces_work == true
      assert List.last(loaded.nodes).parallel_group == "pg1"

      File.rm_rf!(project_dir)
    end
  end
end
