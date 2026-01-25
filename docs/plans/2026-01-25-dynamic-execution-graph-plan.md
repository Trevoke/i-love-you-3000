# Dynamic Execution Graph Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Replace static DAG execution with a dynamic execution graph that grows during pipeline runs, enabling automatic recovery from failures.

**Architecture:** Separate template (dag.json) from execution graph (grows during run). Each node execution creates an ExecutionNode with UUID. Failures trigger graph expansion with recovery nodes.

**Tech Stack:** Elixir, ExUnit, Phoenix LiveView, JSON persistence

---

## Task 1: ExecutionGraph.Node struct

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Test: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/execution_graph_test.exs
defmodule Orchestrator.ExecutionGraphTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Node

  describe "Node struct" do
    test "creates node with required fields" do
      node = %Node{
        id: "exec-abc123",
        node_type: "write-plan",
        agent_config: "planner",
        status: :pending
      }

      assert node.id == "exec-abc123"
      assert node.node_type == "write-plan"
      assert node.agent_config == "planner"
      assert node.status == :pending
      assert node.container_id == nil
      assert node.started_at == nil
      assert node.completed_at == nil
      assert node.output == nil
      assert node.error == nil
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "Orchestrator.ExecutionGraph.Node.__struct__/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/execution_graph.ex
defmodule Orchestrator.ExecutionGraph do
  @moduledoc """
  Dynamic execution graph that grows during pipeline runs.

  Separates template (starting shape from dag.json) from execution
  (what actually happens). Each node execution creates an ExecutionNode
  with a UUID. Failures can trigger graph expansion with recovery nodes.
  """

  defmodule Node do
    @moduledoc """
    A concrete execution node in the graph.
    """
    defstruct [
      :id,           # UUID: "exec-a1b2c3d4"
      :node_type,    # "write-plan", "create-beads", "image-builder"
      :agent_config, # which agent config to use
      :status,       # :pending | :running | :completed | :failed
      :container_id, # "agent-xyz" when spawned
      :started_at,
      :completed_at,
      :output,       # captured output map
      :error         # error info if failed
    ]

    @type t :: %__MODULE__{
            id: String.t(),
            node_type: String.t(),
            agent_config: String.t() | nil,
            status: :pending | :running | :completed | :failed,
            container_id: String.t() | nil,
            started_at: DateTime.t() | nil,
            completed_at: DateTime.t() | nil,
            output: map() | nil,
            error: term() | nil
          }
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add Node struct"
```

---

## Task 2: ExecutionGraph.Edge struct

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
alias Orchestrator.ExecutionGraph.Edge

describe "Edge struct" do
  test "creates edge with required fields" do
    edge = %Edge{
      from: "exec-abc123",
      to: "exec-def456",
      fan_out: false
    }

    assert edge.from == "exec-abc123"
    assert edge.to == "exec-def456"
    assert edge.fan_out == false
  end

  test "fan_out defaults to false" do
    edge = %Edge{from: "a", to: "b"}
    assert edge.fan_out == false
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "Orchestrator.ExecutionGraph.Edge.__struct__/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex, after Node module
defmodule Edge do
  @moduledoc """
  An edge connecting two execution nodes.
  """
  defstruct [
    :from,       # UUID of source node
    :to,         # UUID of target node
    fan_out: false
  ]

  @type t :: %__MODULE__{
          from: String.t(),
          to: String.t() | nil,
          fan_out: boolean()
        }
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add Edge struct"
```

---

## Task 3: ExecutionGraph struct and new/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "ExecutionGraph struct" do
  test "new/1 creates empty graph with id and template_source" do
    graph = ExecutionGraph.new(template_source: "dag.json")

    assert graph.id =~ ~r/^run-[a-f0-9]+$/
    assert graph.template_source == "dag.json"
    assert graph.nodes == %{}
    assert graph.edges == []
    assert graph.root_node == nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.new/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex, after Edge module but inside ExecutionGraph
defstruct [
  :id,
  :template_source,
  nodes: %{},       # %{uuid => Node}
  edges: [],        # [Edge]
  root_node: nil    # UUID of first node
]

@type t :: %__MODULE__{
        id: String.t(),
        template_source: String.t(),
        nodes: %{String.t() => Node.t()},
        edges: [Edge.t()],
        root_node: String.t() | nil
      }

@doc """
Creates a new empty execution graph.
"""
@spec new(keyword()) :: t()
def new(opts \\ []) do
  %__MODULE__{
    id: generate_id(),
    template_source: Keyword.get(opts, :template_source),
    nodes: %{},
    edges: [],
    root_node: nil
  }
end

defp generate_id do
  "run-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add ExecutionGraph struct and new/1"
```

---

## Task 4: from_template/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
alias Orchestrator.DAG

describe "from_template/1" do
  test "creates execution graph from DAG template" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "write-plan", name: "Write Plan", agent_config: "planner"},
        %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}
      ],
      edges: [
        %DAG.Edge{from: "write-plan", to: "create-beads"},
        %DAG.Edge{from: "create-beads", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

    # Should have 2 nodes
    assert map_size(graph.nodes) == 2

    # All nodes should be pending
    assert Enum.all?(graph.nodes, fn {_id, node} -> node.status == :pending end)

    # All nodes should have UUIDs
    assert Enum.all?(graph.nodes, fn {id, node} -> id == node.id end)
    assert Enum.all?(graph.nodes, fn {id, _node} -> id =~ ~r/^exec-/ end)

    # Should preserve node_type from template
    node_types = graph.nodes |> Map.values() |> Enum.map(& &1.node_type) |> Enum.sort()
    assert node_types == ["create-beads", "write-plan"]

    # Should have edges connecting the execution nodes
    assert length(graph.edges) == 2

    # Should have a root node
    assert graph.root_node != nil
    root = graph.nodes[graph.root_node]
    assert root.node_type == "write-plan"
  end

  test "preserves fan_out on edges" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"},
        %DAG.Node{id: "worker", name: "Worker", agent_config: "worker"}
      ],
      edges: [
        %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
        %DAG.Edge{from: "worker", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

    fan_out_edge = Enum.find(graph.edges, & &1.fan_out)
    assert fan_out_edge != nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.from_template/2 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Creates an execution graph from a DAG template.

Each template node becomes an ExecutionNode with a UUID.
Edges are mapped from template node IDs to execution node UUIDs.
"""
@spec from_template(DAG.t(), keyword()) :: t()
def from_template(%DAG{nodes: dag_nodes, edges: dag_edges}, opts \\ []) do
  # Create mapping from template node ID to execution node UUID
  id_mapping =
    dag_nodes
    |> Enum.map(fn dag_node ->
      {dag_node.id, generate_node_id()}
    end)
    |> Map.new()

  # Create execution nodes
  nodes =
    dag_nodes
    |> Enum.map(fn dag_node ->
      exec_id = Map.fetch!(id_mapping, dag_node.id)

      node = %Node{
        id: exec_id,
        node_type: dag_node.id,
        agent_config: dag_node.agent_config,
        status: :pending
      }

      {exec_id, node}
    end)
    |> Map.new()

  # Map edges to use execution node UUIDs
  edges =
    dag_edges
    |> Enum.map(fn dag_edge ->
      %Edge{
        from: Map.fetch!(id_mapping, dag_edge.from),
        to: if(dag_edge.to, do: Map.get(id_mapping, dag_edge.to)),
        fan_out: dag_edge.fan_out || false
      }
    end)

  # Find root node (no incoming edges)
  all_tos = edges |> Enum.map(& &1.to) |> Enum.reject(&is_nil/1) |> MapSet.new()
  root_node = Enum.find_value(nodes, fn {id, _node} -> if id not in all_tos, do: id end)

  %__MODULE__{
    id: generate_id(),
    template_source: Keyword.get(opts, :template_source),
    nodes: nodes,
    edges: edges,
    root_node: root_node
  }
end

defp generate_node_id do
  "exec-#{:crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)}"
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add from_template/1"
```

---

## Task 5: get_node/2 and put_node/2

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "get_node/2" do
  test "returns node by id" do
    node = %Node{id: "exec-123", node_type: "test", status: :pending}
    graph = %ExecutionGraph{nodes: %{"exec-123" => node}}

    assert ExecutionGraph.get_node(graph, "exec-123") == node
  end

  test "returns nil for unknown id" do
    graph = %ExecutionGraph{nodes: %{}}
    assert ExecutionGraph.get_node(graph, "unknown") == nil
  end
end

describe "put_node/2" do
  test "adds or updates node in graph" do
    graph = %ExecutionGraph{nodes: %{}}
    node = %Node{id: "exec-456", node_type: "test", status: :pending}

    updated = ExecutionGraph.put_node(graph, node)

    assert updated.nodes["exec-456"] == node
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.get_node/2 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Gets a node by its UUID.
"""
@spec get_node(t(), String.t()) :: Node.t() | nil
def get_node(%__MODULE__{nodes: nodes}, node_id) do
  Map.get(nodes, node_id)
end

@doc """
Adds or updates a node in the graph.
"""
@spec put_node(t(), Node.t()) :: t()
def put_node(%__MODULE__{nodes: nodes} = graph, %Node{id: id} = node) do
  %{graph | nodes: Map.put(nodes, id, node)}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add get_node/2 and put_node/2"
```

---

## Task 6: mark_running/3

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "mark_running/3" do
  test "updates node to running with container_id and timestamp" do
    node = %Node{id: "exec-123", node_type: "test", status: :pending}
    graph = %ExecutionGraph{nodes: %{"exec-123" => node}}

    updated = ExecutionGraph.mark_running(graph, "exec-123", "agent-xyz")

    running_node = updated.nodes["exec-123"]
    assert running_node.status == :running
    assert running_node.container_id == "agent-xyz"
    assert running_node.started_at != nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.mark_running/3 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Marks a node as running with the given container_id.
"""
@spec mark_running(t(), String.t(), String.t()) :: t()
def mark_running(graph, node_id, container_id) do
  node = get_node(graph, node_id)

  updated_node = %{node |
    status: :running,
    container_id: container_id,
    started_at: DateTime.utc_now()
  }

  put_node(graph, updated_node)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add mark_running/3"
```

---

## Task 7: mark_completed/3 and mark_failed/3

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "mark_completed/3" do
  test "updates node to completed with output and timestamp" do
    node = %Node{id: "exec-123", node_type: "test", status: :running, started_at: DateTime.utc_now()}
    graph = %ExecutionGraph{nodes: %{"exec-123" => node}}
    output = %{"beads" => ["bd-001", "bd-002"]}

    updated = ExecutionGraph.mark_completed(graph, "exec-123", output)

    completed_node = updated.nodes["exec-123"]
    assert completed_node.status == :completed
    assert completed_node.output == output
    assert completed_node.completed_at != nil
  end
end

describe "mark_failed/3" do
  test "updates node to failed with error and timestamp" do
    node = %Node{id: "exec-123", node_type: "test", status: :running, started_at: DateTime.utc_now()}
    graph = %ExecutionGraph{nodes: %{"exec-123" => node}}
    error = {:missing_tool, "bd", "needs CLI"}

    updated = ExecutionGraph.mark_failed(graph, "exec-123", error)

    failed_node = updated.nodes["exec-123"]
    assert failed_node.status == :failed
    assert failed_node.error == error
    assert failed_node.completed_at != nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.mark_completed/3 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Marks a node as completed with the given output.
"""
@spec mark_completed(t(), String.t(), map()) :: t()
def mark_completed(graph, node_id, output) do
  node = get_node(graph, node_id)

  updated_node = %{node |
    status: :completed,
    output: output,
    completed_at: DateTime.utc_now()
  }

  put_node(graph, updated_node)
end

@doc """
Marks a node as failed with the given error.
"""
@spec mark_failed(t(), String.t(), term()) :: t()
def mark_failed(graph, node_id, error) do
  node = get_node(graph, node_id)

  updated_node = %{node |
    status: :failed,
    error: error,
    completed_at: DateTime.utc_now()
  }

  put_node(graph, updated_node)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add mark_completed/3 and mark_failed/3"
```

---

## Task 8: next_runnable/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "next_runnable/1" do
  test "returns root node when all nodes are pending" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag)
    runnable = ExecutionGraph.next_runnable(graph)

    assert length(runnable) == 1
    [node] = runnable
    assert node.node_type == "step-1"
    assert node.status == :pending
  end

  test "returns next pending node after predecessor completes" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag)

    # Find and complete step-1
    step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
    graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

    runnable = ExecutionGraph.next_runnable(graph)

    assert length(runnable) == 1
    [node] = runnable
    assert node.node_type == "step-2"
  end

  test "returns empty list when all nodes completed" do
    dag = %DAG{
      nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
      edges: [%DAG.Edge{from: "step-1", to: nil}]
    }

    graph = ExecutionGraph.from_template(dag)
    step1 = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
    graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

    assert ExecutionGraph.next_runnable(graph) == []
  end

  test "returns empty list when current node is running" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag)
    step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

    # step-2 can't run yet (step-1 still running)
    runnable = ExecutionGraph.next_runnable(graph)
    assert runnable == []
  end

  test "returns empty list for empty graph" do
    graph = ExecutionGraph.new()
    assert ExecutionGraph.next_runnable(graph) == []
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.next_runnable/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Returns list of nodes that are ready to run.

A node is runnable if:
- Its status is :pending
- All predecessor nodes are :completed
"""
@spec next_runnable(t()) :: [Node.t()]
def next_runnable(%__MODULE__{nodes: nodes, edges: edges} = _graph) do
  # Build map of node -> predecessors
  predecessors =
    edges
    |> Enum.reject(&is_nil(&1.to))
    |> Enum.group_by(& &1.to, & &1.from)

  # Find pending nodes whose predecessors are all completed
  nodes
  |> Map.values()
  |> Enum.filter(fn node ->
    node.status == :pending and all_predecessors_completed?(node.id, predecessors, nodes)
  end)
end

defp all_predecessors_completed?(node_id, predecessors, nodes) do
  preds = Map.get(predecessors, node_id, [])

  Enum.all?(preds, fn pred_id ->
    case Map.get(nodes, pred_id) do
      %Node{status: :completed} -> true
      _ -> false
    end
  end)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add next_runnable/1"
```

---

## Task 9: add_recovery_path/3

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "add_recovery_path/3" do
  test "inserts image-builder and retry node after failed node" do
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"},
        %DAG.Node{id: "worker", name: "Worker", agent_config: "worker"}
      ],
      edges: [
        %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
        %DAG.Edge{from: "worker", to: nil}
      ]
    }

    graph = ExecutionGraph.from_template(dag)

    # Find and fail create-beads
    failed_node = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "create-beads")
    graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
    graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})

    # Add recovery path
    graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

    # Should have 4 nodes now (original 2 + image-builder + retry)
    assert map_size(graph.nodes) == 4

    # Should have image-builder node
    image_builder = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "image-builder")
    assert image_builder != nil
    assert image_builder.status == :pending

    # Should have retry node (create-beads again)
    retry_node = graph.nodes
      |> Map.values()
      |> Enum.filter(& &1.node_type == "create-beads")
      |> Enum.find(& &1.status == :pending)
    assert retry_node != nil
    assert retry_node.id != failed_node.id

    # Edge from failed -> image-builder should exist
    edge_to_builder = Enum.find(graph.edges, fn e ->
      e.from == failed_node.id and e.to == image_builder.id
    end)
    assert edge_to_builder != nil

    # Edge from image-builder -> retry should exist
    edge_to_retry = Enum.find(graph.edges, fn e ->
      e.from == image_builder.id and e.to == retry_node.id
    end)
    assert edge_to_retry != nil

    # Edge from retry -> worker should exist (with fan_out preserved)
    worker_node = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "worker")
    edge_to_worker = Enum.find(graph.edges, fn e ->
      e.from == retry_node.id and e.to == worker_node.id
    end)
    assert edge_to_worker != nil
    assert edge_to_worker.fan_out == true
  end

  test "next_runnable returns image-builder after adding recovery path" do
    dag = %DAG{
      nodes: [%DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}],
      edges: [%DAG.Edge{from: "create-beads", to: nil}]
    }

    graph = ExecutionGraph.from_template(dag)
    failed_node = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
    graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})
    graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

    runnable = ExecutionGraph.next_runnable(graph)

    assert length(runnable) == 1
    [node] = runnable
    assert node.node_type == "image-builder"
  end

  test "handles consecutive failures (retry also fails)" do
    dag = %DAG{
      nodes: [%DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "bead-creator"}],
      edges: [%DAG.Edge{from: "create-beads", to: nil}]
    }

    graph = ExecutionGraph.from_template(dag)

    # First failure
    failed_node = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, failed_node.id, "agent-1")
    graph = ExecutionGraph.mark_failed(graph, failed_node.id, {:missing_tool, "bd", "needs CLI"})
    graph = ExecutionGraph.add_recovery_path(graph, failed_node.id, :missing_tool)

    # Complete image-builder
    image_builder = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "image-builder")
    graph = ExecutionGraph.mark_running(graph, image_builder.id, "agent-2")
    graph = ExecutionGraph.mark_completed(graph, image_builder.id, %{})

    # Retry node also fails (different missing tool)
    retry_node = graph.nodes
      |> Map.values()
      |> Enum.filter(& &1.node_type == "create-beads")
      |> Enum.find(& &1.status == :pending)
    graph = ExecutionGraph.mark_running(graph, retry_node.id, "agent-3")
    graph = ExecutionGraph.mark_failed(graph, retry_node.id, {:missing_tool, "curl", "HTTP requests"})

    # Add second recovery path
    graph = ExecutionGraph.add_recovery_path(graph, retry_node.id, :missing_tool)

    # Should now have 6 nodes total: original + 2x(image-builder + retry)
    assert map_size(graph.nodes) == 5

    # Next runnable should be new image-builder
    runnable = ExecutionGraph.next_runnable(graph)
    assert length(runnable) == 1
    [next] = runnable
    assert next.node_type == "image-builder"
    assert next.id != image_builder.id
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.add_recovery_path/3 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Adds a recovery path after a failed node.

For :missing_tool recovery:
1. Creates an image-builder node
2. Creates a retry node (same type as failed)
3. Wires: failed -> image-builder -> retry -> (original successors)
"""
@spec add_recovery_path(t(), String.t(), atom()) :: t()
def add_recovery_path(graph, failed_node_id, :missing_tool) do
  failed_node = get_node(graph, failed_node_id)

  # Create image-builder node
  image_builder = %Node{
    id: generate_node_id(),
    node_type: "image-builder",
    agent_config: "image-builder",
    status: :pending
  }

  # Create retry node (same type as failed)
  retry_node = %Node{
    id: generate_node_id(),
    node_type: failed_node.node_type,
    agent_config: failed_node.agent_config,
    status: :pending
  }

  # Find edges FROM the failed node (to reconnect to retry)
  {outgoing_edges, other_edges} =
    Enum.split_with(graph.edges, fn e -> e.from == failed_node_id end)

  # Create new edges:
  # 1. failed -> image-builder
  # 2. image-builder -> retry
  # 3. retry -> (original successors, with original properties like fan_out)
  new_edges = [
    %Edge{from: failed_node_id, to: image_builder.id, fan_out: false},
    %Edge{from: image_builder.id, to: retry_node.id, fan_out: false}
  ]

  # Reconnect outgoing edges from retry instead of failed
  reconnected_edges =
    Enum.map(outgoing_edges, fn edge ->
      %{edge | from: retry_node.id}
    end)

  %{graph |
    nodes: graph.nodes
      |> Map.put(image_builder.id, image_builder)
      |> Map.put(retry_node.id, retry_node),
    edges: other_edges ++ new_edges ++ reconnected_edges
  }
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add add_recovery_path/3"
```

---

## Task 10: Persistence - save/2 and load/2

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Create: `apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
defmodule Orchestrator.ExecutionGraph.PersistenceTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.{Node, Persistence}
  alias Orchestrator.DAG

  setup do
    test_dir = Path.join(System.tmp_dir!(), "eg_persist_#{System.unique_integer([:positive])}")
    File.mkdir_p!(test_dir)
    on_exit(fn -> File.rm_rf!(test_dir) end)
    %{project_path: test_dir}
  end

  describe "save/2 and load/2" do
    test "round-trips execution graph", %{project_path: project_path} do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
          %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: "step-2"},
          %DAG.Edge{from: "step-2", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag, template_source: "dag.json")

      # Mark first node as completed
      step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{"result" => "ok"})

      # Save
      :ok = Persistence.save(project_path, graph)

      # Load
      {:ok, loaded} = Persistence.load(project_path, graph.id)

      assert loaded.id == graph.id
      assert loaded.template_source == graph.template_source
      assert map_size(loaded.nodes) == 2
      assert length(loaded.edges) == 2

      # Verify node state was preserved
      loaded_step1 = loaded.nodes[step1.id]
      assert loaded_step1.status == :completed
      assert loaded_step1.output == %{"result" => "ok"}
    end

    test "returns error for unknown run", %{project_path: project_path} do
      assert {:error, :not_found} = Persistence.load(project_path, "run-unknown")
    end

    test "returns error for corrupted JSON", %{project_path: project_path} do
      # Create run directory with corrupted JSON
      run_id = "run-corrupted"
      run_dir = Path.join([project_path, ".i-love-you-3000", "runs", run_id])
      File.mkdir_p!(run_dir)
      File.write!(Path.join(run_dir, "graph.json"), "{ invalid json")

      assert {:error, :invalid_json} = Persistence.load(project_path, run_id)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: FAIL with "Orchestrator.ExecutionGraph.Persistence.save/2 is undefined"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex
defmodule Orchestrator.ExecutionGraph.Persistence do
  @moduledoc """
  Persists execution graphs to disk.

  Storage layout:
    .i-love-you-3000/runs/<run-id>/graph.json
  """

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.{Node, Edge}

  @runs_dir ".i-love-you-3000/runs"

  @doc """
  Saves an execution graph to disk.
  """
  @spec save(String.t(), ExecutionGraph.t()) :: :ok | {:error, term()}
  def save(project_path, %ExecutionGraph{id: run_id} = graph) do
    run_dir = Path.join([project_path, @runs_dir, run_id])
    File.mkdir_p!(run_dir)

    graph_path = Path.join(run_dir, "graph.json")
    content = Jason.encode!(to_map(graph), pretty: true)
    File.write!(graph_path, content)
    :ok
  end

  @doc """
  Loads an execution graph from disk.
  """
  @spec load(String.t(), String.t()) :: {:ok, ExecutionGraph.t()} | {:error, :not_found | :invalid_json}
  def load(project_path, run_id) do
    graph_path = Path.join([project_path, @runs_dir, run_id, "graph.json"])

    case File.read(graph_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, from_map(data)}
          {:error, _} -> {:error, :invalid_json}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, _reason} ->
        {:error, :not_found}
    end
  end

  defp to_map(%ExecutionGraph{} = graph) do
    %{
      "id" => graph.id,
      "template_source" => graph.template_source,
      "root_node" => graph.root_node,
      "nodes" => graph.nodes |> Enum.map(fn {_id, node} -> node_to_map(node) end),
      "edges" => Enum.map(graph.edges, &edge_to_map/1)
    }
  end

  defp node_to_map(%Node{} = node) do
    %{
      "id" => node.id,
      "node_type" => node.node_type,
      "agent_config" => node.agent_config,
      "status" => Atom.to_string(node.status),
      "container_id" => node.container_id,
      "started_at" => if(node.started_at, do: DateTime.to_iso8601(node.started_at)),
      "completed_at" => if(node.completed_at, do: DateTime.to_iso8601(node.completed_at)),
      "output" => node.output,
      "error" => if(node.error, do: inspect(node.error))
    }
  end

  defp edge_to_map(%Edge{} = edge) do
    %{
      "from" => edge.from,
      "to" => edge.to,
      "fan_out" => edge.fan_out
    }
  end

  defp from_map(data) do
    nodes =
      data["nodes"]
      |> Enum.map(&node_from_map/1)
      |> Map.new(fn node -> {node.id, node} end)

    edges = Enum.map(data["edges"], &edge_from_map/1)

    %ExecutionGraph{
      id: data["id"],
      template_source: data["template_source"],
      root_node: data["root_node"],
      nodes: nodes,
      edges: edges
    }
  end

  defp node_from_map(data) do
    %Node{
      id: data["id"],
      node_type: data["node_type"],
      agent_config: data["agent_config"],
      status: String.to_existing_atom(data["status"]),
      container_id: data["container_id"],
      started_at: parse_datetime(data["started_at"]),
      completed_at: parse_datetime(data["completed_at"]),
      output: data["output"],
      error: data["error"]
    }
  end

  defp edge_from_map(data) do
    %Edge{
      from: data["from"],
      to: data["to"],
      fan_out: data["fan_out"] || false
    }
  end

  defp parse_datetime(nil), do: nil
  defp parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
git commit -m "feat(execution_graph): add Persistence module"
```

---

## Task 11: Persistence - list_runs/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to persistence_test.exs
describe "list_runs/1" do
  test "lists all runs for a project", %{project_path: project_path} do
    dag = %DAG{
      nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
      edges: [%DAG.Edge{from: "step-1", to: nil}]
    }

    # Create two runs
    graph1 = ExecutionGraph.from_template(dag)
    graph2 = ExecutionGraph.from_template(dag)

    :ok = Persistence.save(project_path, graph1)
    :ok = Persistence.save(project_path, graph2)

    runs = Persistence.list_runs(project_path)

    assert length(runs) == 2
    run_ids = Enum.map(runs, & &1.id)
    assert graph1.id in run_ids
    assert graph2.id in run_ids
  end

  test "returns empty list when no runs exist", %{project_path: project_path} do
    assert Persistence.list_runs(project_path) == []
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: FAIL with "Persistence.list_runs/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to persistence.ex
@doc """
Lists all runs for a project.
Returns list of ExecutionGraph structs (summary only - nodes/edges loaded).
"""
@spec list_runs(String.t()) :: [ExecutionGraph.t()]
def list_runs(project_path) do
  runs_dir = Path.join(project_path, @runs_dir)

  case File.ls(runs_dir) do
    {:ok, dirs} ->
      dirs
      |> Enum.filter(&String.starts_with?(&1, "run-"))
      |> Enum.map(fn run_id ->
        case load(project_path, run_id) do
          {:ok, graph} -> graph
          {:error, _} -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)

    {:error, _} ->
      []
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
git commit -m "feat(execution_graph): add list_runs/1"
```

---

## Task 12: Persistence - get_active/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to persistence_test.exs
describe "get_active/1" do
  test "returns running graph", %{project_path: project_path} do
    dag = %DAG{
      nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
      edges: [%DAG.Edge{from: "step-1", to: nil}]
    }

    graph = ExecutionGraph.from_template(dag)
    step1 = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")

    :ok = Persistence.save(project_path, graph)

    assert {:ok, active} = Persistence.get_active(project_path)
    assert active.id == graph.id
  end

  test "returns :none when no active runs", %{project_path: project_path} do
    dag = %DAG{
      nodes: [%DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"}],
      edges: [%DAG.Edge{from: "step-1", to: nil}]
    }

    # Create and complete a run
    graph = ExecutionGraph.from_template(dag)
    step1 = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
    graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

    :ok = Persistence.save(project_path, graph)

    assert :none = Persistence.get_active(project_path)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: FAIL with "Persistence.get_active/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to persistence.ex
@doc """
Gets the currently active (running) execution graph, if any.
"""
@spec get_active(String.t()) :: {:ok, ExecutionGraph.t()} | :none
def get_active(project_path) do
  runs = list_runs(project_path)

  case Enum.find(runs, &has_running_node?/1) do
    nil -> :none
    graph -> {:ok, graph}
  end
end

defp has_running_node?(%ExecutionGraph{nodes: nodes}) do
  Enum.any?(nodes, fn {_id, node} -> node.status == :running end)
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
git commit -m "feat(execution_graph): add get_active/1"
```

---

## Task 12b: Persistence - list_available_designs/1

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs`

**Context:** This function is migrated from PipelineRuns. It lists design documents that can be used to start pipelines.

**Step 1: Write the failing test**

```elixir
# Add to persistence_test.exs
describe "list_available_designs/1" do
  test "lists design documents from docs/plans", %{project_path: project_path} do
    plans_dir = Path.join(project_path, "docs/plans")
    File.mkdir_p!(plans_dir)

    # Create some design docs
    File.write!(Path.join(plans_dir, "2026-01-01-feature-a-design.md"), "# Feature A")
    File.write!(Path.join(plans_dir, "2026-01-02-feature-b-design.md"), "# Feature B")
    File.write!(Path.join(plans_dir, "2026-01-03-implementation-plan.md"), "# Plan")  # Not a design

    designs = Persistence.list_available_designs(project_path)

    assert length(designs) == 2
    assert "docs/plans/2026-01-01-feature-a-design.md" in designs
    assert "docs/plans/2026-01-02-feature-b-design.md" in designs
  end

  test "returns empty list when no designs exist", %{project_path: project_path} do
    assert Persistence.list_available_designs(project_path) == []
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs::"list_available_designs/1" --trace`
Expected: FAIL with "Persistence.list_available_designs/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to persistence.ex
@doc """
Lists available design docs for pipeline runs.
Design docs are markdown files ending in `-design.md` in the docs/plans directory.
"""
@spec list_available_designs(String.t()) :: [String.t()]
def list_available_designs(project_path) do
  plans_dir = Path.join(project_path, "docs/plans")

  case File.ls(plans_dir) do
    {:ok, files} ->
      files
      |> Enum.filter(&String.ends_with?(&1, "-design.md"))
      |> Enum.map(&"docs/plans/#{&1}")

    {:error, _} ->
      []
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph/persistence.ex apps/orchestrator/test/orchestrator/execution_graph/persistence_test.exs
git commit -m "feat(persistence): add list_available_designs/1"
```

---

## Task 13: ExecutionGraph - status/1 helper

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/execution_graph.ex`
- Modify: `apps/orchestrator/test/orchestrator/execution_graph_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to execution_graph_test.exs
describe "status/1" do
  test "returns :pending when all nodes pending" do
    graph = %ExecutionGraph{
      nodes: %{
        "a" => %Node{id: "a", status: :pending},
        "b" => %Node{id: "b", status: :pending}
      }
    }
    assert ExecutionGraph.status(graph) == :pending
  end

  test "returns :running when any node running" do
    graph = %ExecutionGraph{
      nodes: %{
        "a" => %Node{id: "a", status: :completed},
        "b" => %Node{id: "b", status: :running}
      }
    }
    assert ExecutionGraph.status(graph) == :running
  end

  test "returns :completed when all nodes completed" do
    graph = %ExecutionGraph{
      nodes: %{
        "a" => %Node{id: "a", status: :completed},
        "b" => %Node{id: "b", status: :completed}
      }
    }
    assert ExecutionGraph.status(graph) == :completed
  end

  test "returns :failed when any node failed and none running" do
    graph = %ExecutionGraph{
      nodes: %{
        "a" => %Node{id: "a", status: :completed},
        "b" => %Node{id: "b", status: :failed}
      }
    }
    assert ExecutionGraph.status(graph) == :failed
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: FAIL with "ExecutionGraph.status/1 is undefined"

**Step 3: Write minimal implementation**

```elixir
# Add to execution_graph.ex
@doc """
Returns the overall status of the execution graph.
"""
@spec status(t()) :: :pending | :running | :completed | :failed
def status(%__MODULE__{nodes: nodes}) do
  statuses = nodes |> Map.values() |> Enum.map(& &1.status)

  cond do
    :running in statuses -> :running
    Enum.all?(statuses, &(&1 == :completed)) -> :completed
    :failed in statuses -> :failed
    true -> :pending
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/execution_graph_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/execution_graph.ex apps/orchestrator/test/orchestrator/execution_graph_test.exs
git commit -m "feat(execution_graph): add status/1 helper"
```

---

## Task 14a: Update PipelineExecutor struct to use ExecutionGraph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to pipeline_executor_test.exs
describe "ExecutionGraph integration - struct" do
  test "get_state returns graph field", %{project_path: project_path} do
    {:ok, pid} =
      PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

    state = PipelineExecutor.get_state(pid)

    # Should have a graph
    assert state.graph != nil
    assert state.graph.id =~ ~r/^run-/

    # Should have active_nodes map for parallel execution
    assert state.active_nodes != nil
    assert is_map(state.active_nodes)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - struct" --trace`
Expected: FAIL with "KeyError: key :graph not found"

**Step 3: Write minimal implementation**

```elixir
# In pipeline_executor.ex, update defstruct:
defstruct [
  :project_path,
  :design_doc,
  :run_id,
  :graph,              # ExecutionGraph (replaces :dag, :current_node, :completed_nodes)
  :supervisor,
  :pubsub,
  :max_workers,
  :rebuild_task,
  :failed_node,
  status: :running,
  active_nodes: %{},   # %{exec_node_id => container_id} for parallel execution
  node_outputs: %{},
  worker_outputs: %{},
  pending_beads: []
]

# Update alias at top of module:
alias Orchestrator.{AgentConfig, ExecutionGraph, ProjectImageBuilder, SandboxSupervisor}
alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - struct" --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "refactor(pipeline_executor): add graph and active_nodes to struct"
```

---

## Task 14b: Update PipelineExecutor init/1 to create ExecutionGraph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to pipeline_executor_test.exs
describe "ExecutionGraph integration - init" do
  test "init creates ExecutionGraph from DAG template", %{project_path: project_path} do
    {:ok, pid} =
      PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

    state = PipelineExecutor.get_state(pid)

    # Graph should have execution nodes matching DAG
    assert map_size(state.graph.nodes) == 2

    # All nodes should have exec- prefixed UUIDs
    assert Enum.all?(state.graph.nodes, fn {id, _} -> String.starts_with?(id, "exec-") end)

    # Node types should match original DAG node IDs
    node_types = state.graph.nodes |> Map.values() |> Enum.map(& &1.node_type) |> Enum.sort()
    assert node_types == ["step-1", "step-2"]

    # Graph should be persisted
    {:ok, loaded} = GraphPersistence.load(project_path, state.graph.id)
    assert loaded.id == state.graph.id
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - init" --trace`
Expected: FAIL - graph not created from template

**Step 3: Write minimal implementation**

```elixir
# In pipeline_executor.ex, update init/1:
@impl true
def init(opts) do
  project_path = Keyword.fetch!(opts, :project_path)
  design_doc = Keyword.fetch!(opts, :design_doc)
  max_workers = Keyword.get(opts, :max_workers, 3)
  supervisor = Keyword.get(opts, :supervisor, SandboxSupervisor)
  pubsub = Keyword.get(opts, :pubsub)

  # Load DAG template and create ExecutionGraph
  dag = Orchestrator.DAG.load(project_path)
  graph = ExecutionGraph.from_template(dag, template_source: design_doc)

  # Ensure runs directory exists
  runs_dir = Path.join([project_path, ".i-love-you-3000", "runs"])
  File.mkdir_p!(runs_dir)

  # Persist initial graph state
  :ok = GraphPersistence.save(project_path, graph)

  state = %__MODULE__{
    project_path: project_path,
    design_doc: design_doc,
    run_id: graph.id,
    graph: graph,
    supervisor: supervisor,
    pubsub: pubsub,
    max_workers: max_workers,
    active_nodes: %{}
  }

  # Subscribe to sandbox events if pubsub configured
  if pubsub do
    project_id = Path.basename(project_path)
    Phoenix.PubSub.subscribe(pubsub, "sandbox:#{project_id}")
  end

  # Start first runnable node
  send(self(), :start_next_runnable)

  {:ok, state}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - init" --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "refactor(pipeline_executor): init creates ExecutionGraph from template"
```

---

## Task 14c: Update PipelineExecutor node execution to use graph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to pipeline_executor_test.exs
describe "ExecutionGraph integration - node execution" do
  test "first node is marked running after init", %{project_path: project_path} do
    {:ok, pid} =
      PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/2026-01-19-test-design.md"
      )

    # Give it a moment to start first node
    Process.sleep(50)

    state = PipelineExecutor.get_state(pid)

    # First node should be running
    running_nodes = state.graph.nodes
      |> Map.values()
      |> Enum.filter(& &1.status == :running)

    assert length(running_nodes) == 1
    [running] = running_nodes
    assert running.node_type == "step-1"
    assert running.container_id != nil

    # Should be tracked in active_nodes
    assert Map.has_key?(state.active_nodes, running.id)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - node execution" --trace`
Expected: FAIL - node not marked running in graph

**Step 3: Write minimal implementation**

```elixir
# In pipeline_executor.ex, add/update:
@impl true
def handle_info(:start_next_runnable, state) do
  case ExecutionGraph.next_runnable(state.graph) do
    [] ->
      # No more nodes to run - check if completed or failed
      handle_pipeline_done(state)

    [node | _rest] ->
      # Start the next runnable node
      case start_execution_node(state, node) do
        {:ok, container_id, new_graph} ->
          new_active = Map.put(state.active_nodes, node.id, container_id)
          new_state = %{state | graph: new_graph, active_nodes: new_active}
          GraphPersistence.save(state.project_path, new_graph)
          broadcast_state_change(new_state, {:node_started, node.id, node.node_type})
          {:noreply, new_state}

        {:error, reason} ->
          Logger.error("Failed to start node #{node.id}: #{inspect(reason)}")
          new_graph = ExecutionGraph.mark_failed(state.graph, node.id, reason)
          GraphPersistence.save(state.project_path, new_graph)
          {:noreply, %{state | graph: new_graph, status: :failed}}
      end
  end
end

defp start_execution_node(state, %ExecutionGraph.Node{} = node) do
  context = build_context_prompt(state)

  case SandboxSupervisor.spawn_worker(
         state.supervisor,
         project_id: Path.basename(state.project_path),
         codebase_path: state.project_path,
         bead_id: "pipeline-#{state.run_id}-#{node.id}",
         bead_title: node.node_type,
         agent_config: node.agent_config,
         context_prompt: context,
         env: []
       ) do
    {:ok, container} ->
      new_graph = ExecutionGraph.mark_running(state.graph, node.id, container.id)
      {:ok, container.id, new_graph}

    {:error, reason} ->
      {:error, reason}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs::"ExecutionGraph integration - node execution" --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "refactor(pipeline_executor): node execution updates graph"
```

---

## Task 14d: Update PipelineExecutor completion handlers to use graph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to pipeline_executor_test.exs
describe "ExecutionGraph integration - completion" do
  test "node completion updates graph and advances to next", %{project_path: project_path} do
    # This test requires mocking sandbox supervisor - see existing test patterns
    # Test that when we receive success message, graph is updated
    # and next_runnable is started
  end
end
```

**Step 2-5:** Update handle_info for sandbox_output success to use graph.mark_completed and trigger :start_next_runnable

**Commit message:** `refactor(pipeline_executor): completion handlers update graph`

---

## Task 14e: Update PipelineExecutor failure/recovery to use graph

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Modify: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to pipeline_executor_test.exs
describe "ExecutionGraph integration - recovery" do
  test "missing_tool failure adds recovery path to graph" do
    # Test that when node fails with missing_tool,
    # ExecutionGraph.add_recovery_path is called
    # and image-builder becomes next runnable
  end
end
```

**Step 2-5:** Update handle_agent_failure to use graph.mark_failed and graph.add_recovery_path

**Commit message:** `refactor(pipeline_executor): failure recovery uses graph`

---

## Task 14f: Update broadcast_state_change to include execution node info

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Write the failing test**

```elixir
# Test that broadcasts include execution node UUID and node_type
test "broadcasts include exec_id and node_type" do
  # Subscribe to pubsub, trigger event, verify message format
end
```

**Step 2-5:** Update broadcast_state_change to send `{:node_started, exec_id, node_type}` etc.

**Commit message:** `refactor(pipeline_executor): broadcasts include exec node info`

---

## Task 15: Update DashboardLive - open_agent_from_activity handler

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to dashboard_live_test.exs
describe "handle_event open_agent_from_activity with nil node" do
  test "opens agent panel for agents without node_id (like image-builder)", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # Trigger the event with only container (no node)
    render_click(view, "open_agent_from_activity", %{"container" => "agent-img-builder"})

    # Panel should be open
    html = render(view)
    refute html =~ ~r/agent-detail-panel[^>]*translate-x-full/
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs::"handle_event open_agent_from_activity with nil node" --trace`
Expected: FAIL with FunctionClauseError

**Step 3: Write minimal implementation**

```elixir
# Add to dashboard_live.ex - new handler clause BEFORE the existing one
@impl true
def handle_event("open_agent_from_activity", %{"container" => container_id} = params, socket) do
  node_id = Map.get(params, "node")  # May be nil for infra agents

  {:noreply,
   socket
   |> assign(:agent_panel_open, true)
   |> assign(:agent_panel_node, node_id)
   |> assign(:agent_panel_container, container_id)}
end
```

And remove the old pattern-matching handler that required both keys.

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "fix(dashboard): handle open_agent_from_activity with nil node_id"
```

---

## Task 16: Update AgentDetailPanel - handle nil node_id

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to agent_detail_panel_test.exs
describe "rendering with nil node_id" do
  test "shows container_id in header when node_id is nil" do
    assigns = %{
      id: "agent-detail-panel",
      visible: true,
      node_id: nil,
      container_id: "agent-img-builder",
      status: :running,
      project_path: "/tmp/test",
      messages: []
    }

    html = render_component(AgentDetailPanel, assigns)

    # Should show container_id since no node_id
    assert html =~ "agent-img-builder"
    # Should NOT have retry button (no node to retry)
    refute html =~ "Retry Node"
  end

  test "hides correction input when node_id is nil" do
    assigns = %{
      id: "agent-detail-panel",
      visible: true,
      node_id: nil,
      container_id: "agent-img-builder",
      status: :failed,  # Would normally show correction input
      project_path: "/tmp/test",
      messages: []
    }

    html = render_component(AgentDetailPanel, assigns)

    # Should NOT have correction input (no node to send corrections to)
    refute html =~ "Send correction"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs::"rendering with nil node_id" --trace`
Expected: FAIL

**Step 3: Write minimal implementation**

```elixir
# Update agent_detail_panel.ex render function

# In the header section, update to handle nil node_id:
<h3 class="font-semibold text-gray-100">
  {if @node_id, do: @node_id, else: "Agent"}
</h3>

# Update can_correct? to also check node_id:
defp can_correct?(status, node_id) do
  node_id != nil and status in [:failed, :stopped, nil]
end

# In the template, update the :if condition:
<div :if={can_correct?(@status, @node_id)} class="p-4 border-t border-gray-700">
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs
git commit -m "fix(agent_panel): handle nil node_id gracefully"
```

---

## Task 17: Update PipelineProgress to render ExecutionGraph

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs`

**Step 1: Write the failing test**

```elixir
# apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
defmodule OrchestratorWebWeb.Components.PipelineProgressTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.PipelineProgress
  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Node
  alias Orchestrator.DAG

  describe "rendering execution graph" do
    test "renders nodes with correct status colors" do
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test"},
          %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test"}
        ],
        edges: [
          %DAG.Edge{from: "step-1", to: "step-2"},
          %DAG.Edge{from: "step-2", to: nil}
        ]
      }

      graph = ExecutionGraph.from_template(dag)
      step1 = graph.nodes |> Map.values() |> Enum.find(& &1.node_type == "step-1")
      graph = ExecutionGraph.mark_running(graph, step1.id, "agent-1")
      graph = ExecutionGraph.mark_completed(graph, step1.id, %{})

      assigns = %{
        id: "pipeline-progress",
        graph: graph,
        on_node_click: nil
      }

      html = render_component(PipelineProgress, assigns)

      # Completed node should have green indicator
      assert html =~ "step-1"
      assert html =~ "bg-green"  # completed color

      # Pending node should have gray indicator
      assert html =~ "step-2"
      assert html =~ "bg-gray"  # pending color
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs --trace`
Expected: FAIL

**Step 3: Write minimal implementation**

Update `pipeline_progress.ex` to accept and render an ExecutionGraph instead of static DAG items.

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_progress_test.exs
git commit -m "refactor(pipeline_progress): render ExecutionGraph nodes"
```

---

## Task 17b: Update DashboardLive mount to use ExecutionGraph.Persistence

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to dashboard_live_test.exs
alias Orchestrator.ExecutionGraph
alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

describe "mount with active ExecutionGraph" do
  test "restores active graph on mount", %{conn: conn} do
    # Create and save an active graph
    project_path = Application.get_env(:orchestrator, :test_project_path)
    dag = Orchestrator.DAG.load(project_path)
    graph = ExecutionGraph.from_template(dag)
    step1 = graph.nodes |> Map.values() |> hd()
    graph = ExecutionGraph.mark_running(graph, step1.id, "agent-test")
    :ok = GraphPersistence.save(project_path, graph)

    {:ok, _view, html} = live(conn, "/projects/test-project")

    # Should show pipeline progress with the running graph
    assert html =~ "pipeline-progress"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs::"mount with active ExecutionGraph" --trace`
Expected: FAIL - mount uses old PipelineRuns API

**Step 3: Write minimal implementation**

```elixir
# In dashboard_live.ex, update mount/3:
alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

def mount(%{"project" => project_id}, _session, socket) do
  project_path = get_project_path(project_id)

  # ... existing setup ...

  # Check for active execution graph
  {graph, pipeline_run} = case GraphPersistence.get_active(project_path) do
    {:ok, graph} -> {graph, graph}  # Use graph as pipeline_run for backwards compat
    :none -> {nil, nil}
  end

  socket = assign(socket,
    # ... existing assigns ...
    graph: graph,
    pipeline_run: pipeline_run
  )

  {:ok, socket}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "refactor(dashboard): mount uses ExecutionGraph.Persistence"
```

---

## Task 17c: Update DashboardLive to pass graph to PipelineProgress

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs`

**Step 1: Write the failing test**

```elixir
# Add to dashboard_live_test.exs
describe "PipelineProgress receives graph" do
  test "renders PipelineProgress with execution graph", %{conn: conn} do
    # Setup active graph as in previous test
    {:ok, view, _html} = live(conn, "/projects/test-project")

    # PipelineProgress should receive graph prop
    # Check that nodes are rendered with exec- prefixed IDs
    html = render(view)
    assert html =~ ~r/exec-[a-f0-9]+/
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs::"PipelineProgress receives graph" --trace`
Expected: FAIL - still passing old items format

**Step 3: Write minimal implementation**

```elixir
# In dashboard_live.ex template, update PipelineProgress component:
<.live_component
  module={PipelineProgress}
  id="pipeline-progress"
  graph={@graph}
  on_node_click={fn node_id -> send(self(), {:open_node_panel, node_id}) end}
/>
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex apps/orchestrator_web/test/orchestrator_web_web/live/dashboard_live_test.exs
git commit -m "refactor(dashboard): pass graph to PipelineProgress"
```

---

## Task 17d: Update PipelineStarter to use Persistence.list_available_designs

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_starter.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web_web/live/components/pipeline_starter_test.exs`

**Step 1: Write the failing test**

```elixir
# Update existing tests to use new API
test "lists available designs from Persistence" do
  # Verify PipelineStarter calls Persistence.list_available_designs
end
```

**Step 2-5:** Update PipelineStarter to use `ExecutionGraph.Persistence.list_available_designs/1`

**Commit message:** `refactor(pipeline_starter): use Persistence.list_available_designs`

---

## Task 18: Delete deprecated PipelineRuns module

**Files:**
- Delete: `apps/orchestrator/lib/orchestrator/pipeline_runs.ex`
- Delete: `apps/orchestrator/test/orchestrator/pipeline_runs_test.exs`
- Modify: Any files that import PipelineRuns to use ExecutionGraph.Persistence instead

**Step 1: Find all usages**

Run: `grep -r "PipelineRuns" apps/`

**Step 2: Update usages to use ExecutionGraph.Persistence**

For each usage:
- `PipelineRuns.create` → Create ExecutionGraph from template and save with Persistence
- `PipelineRuns.update` → Load graph, update, save with Persistence
- `PipelineRuns.get` → `Persistence.load`
- `PipelineRuns.get_active` → `Persistence.get_active`
- `PipelineRuns.list_available_designs` → Keep or move to new location

**Step 3: Run all tests**

Run: `mix test`
Expected: PASS

**Step 4: Delete files**

```bash
rm apps/orchestrator/lib/orchestrator/pipeline_runs.ex
rm apps/orchestrator/test/orchestrator/pipeline_runs_test.exs
```

**Step 5: Commit**

```bash
git add -A
git commit -m "refactor: replace PipelineRuns with ExecutionGraph.Persistence"
```

---

## Migration Notes

**Existing pipeline-runs.json:**
- Old runs stored in `.i-love-you-3000/pipeline-runs.json` will NOT be migrated
- They are all failed runs based on current state
- New runs will be stored in `.i-love-you-3000/runs/<run-id>/graph.json`
- The old file can be deleted after Task 18 is complete

**Backwards compatibility:**
- During migration, both PipelineRuns and ExecutionGraph.Persistence may coexist briefly
- Task 18 should only be executed after all other tasks pass tests

---

## Summary

**Tasks 1-8:** ExecutionGraph core - Node, Edge, struct, operations
**Task 9:** Recovery path - add_recovery_path/3 with consecutive failure support
**Tasks 10-12b:** Persistence - save, load, list_runs, get_active, list_available_designs
**Task 13:** ExecutionGraph status helper
**Tasks 14a-14f:** PipelineExecutor integration (split into 6 subtasks)
**Tasks 15-16:** Agent panel nil node_id fix
**Task 17:** PipelineProgress renders ExecutionGraph
**Tasks 17b-17d:** DashboardLive integration (mount, graph prop, starter)
**Task 18:** Delete deprecated PipelineRuns module

Each task follows TDD:
1. Write failing test
2. Run test, verify it fails
3. Write minimal implementation
4. Run test, verify it passes
5. Commit

Total: 24 tasks (including subtasks), ~60 TDD cycles
