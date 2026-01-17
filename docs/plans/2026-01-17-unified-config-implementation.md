# Unified Config Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Update DAG nodes to use `agent_config` + `prompt` instead of `skill` file references.

**Architecture:** Remove per-project skill markdown files. DAG nodes get `agent_config` (reference to AgentConfig) and `prompt` (inline task instruction). The editor changes from editing skill files to editing node properties directly.

**Tech Stack:** Elixir, Phoenix LiveView, JSON

---

## Task 1: Update DAG.Node Struct

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web/dag.ex`
- Modify: `apps/orchestrator_web/test/orchestrator_web/dag_test.exs` (create if needed)

**Step 1: Write failing test**

Create test file:
```elixir
# apps/orchestrator_web/test/orchestrator_web/dag_test.exs
defmodule OrchestratorWeb.DAGTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.DAG

  describe "from JSON" do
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
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/dag_test.exs --trace`
Expected: FAIL (from_map is private, fields don't exist)

**Step 3: Update DAG.Node struct and parsing**

In `dag.ex`:

```elixir
# Update Node struct (around line 8-10)
defmodule Node do
  defstruct [:id, :name, :description, :agent_config, :prompt]
end
```

```elixir
# Update node_from_map (around line 98-105)
defp node_from_map(%{"id" => id} = map) do
  %Node{
    id: id,
    name: Map.get(map, "name", id),
    description: Map.get(map, "description", ""),
    agent_config: Map.get(map, "agent_config"),
    prompt: Map.get(map, "prompt")
  }
end
```

```elixir
# Update node_to_map (around line 123-125)
defp node_to_map(%Node{} = n) do
  %{
    "id" => n.id,
    "name" => n.name,
    "description" => n.description,
    "agent_config" => n.agent_config,
    "prompt" => n.prompt
  }
  |> Enum.reject(fn {_k, v} -> is_nil(v) end)
  |> Map.new()
end
```

Also make `from_map/1` public by removing `defp`:
```elixir
def from_map(%{"nodes" => nodes, "edges" => edges}) do
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator_web/test/orchestrator_web/dag_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: update DAG.Node to use agent_config and prompt"
```

---

## Task 2: Update DAG Editor - Remove Skill File Editing

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`

**Step 1: Remove skill-related assigns and imports**

In `dag_editor.ex`, update mount and remove Skills alias:

```elixir
# Remove this alias (line 4)
# alias OrchestratorWeb.{DAG, Skills}
# Replace with:
alias OrchestratorWeb.DAG
alias Orchestrator.AgentConfig

@impl true
def mount(socket) do
  {:ok,
   socket
   |> assign(:items, [])
   |> assign(:editing_node, nil)
   |> assign(:available_configs, [])}
end
```

**Step 2: Update the update/2 callback to load agent configs**

```elixir
@impl true
def update(%{project_path: project_path} = assigns, socket) do
  dag = DAG.load(project_path)
  items = DAG.list_items(dag)
  configs = AgentConfig.list()

  {:ok,
   socket
   |> assign(assigns)
   |> assign(:dag, dag)
   |> assign(:items, items)
   |> assign(:available_configs, configs)}
end
```

**Step 3: Run compilation to verify no errors**

Run: `mix compile`
Expected: Compiles (may have warnings about unused functions)

**Step 4: Commit**

```bash
git add -A
git commit -m "refactor: remove skill file editing from DAG editor"
```

---

## Task 3: Update DAG Editor - Add Node Event

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`

**Step 1: Replace add_skill with add_node**

```elixir
@impl true
def handle_event("add_node", _params, socket) do
  id = "node-#{:rand.uniform(100000)}"

  node = %DAG.Node{
    id: id,
    name: "New Node",
    description: "Description here",
    agent_config: nil,
    prompt: nil
  }

  dag = %{socket.assigns.dag | nodes: socket.assigns.dag.nodes ++ [node]}
  dag = add_edge_to_end(dag, id)

  DAG.save(socket.assigns.project_path, dag)
  items = DAG.list_items(dag)

  {:noreply, assign(socket, dag: dag, items: items)}
end
```

**Step 2: Replace edit_skill with edit_node**

```elixir
@impl true
def handle_event("edit_node", %{"id" => id}, socket) do
  node = Enum.find(socket.assigns.dag.nodes, &(&1.id == id))

  if node do
    {:noreply, assign(socket, editing_node: node)}
  else
    {:noreply, socket}
  end
end
```

**Step 3: Add save_node and cancel_edit handlers**

```elixir
@impl true
def handle_event("save_node", params, socket) do
  node = socket.assigns.editing_node

  if node do
    updated_node = %{node |
      name: params["name"] || node.name,
      description: params["description"] || node.description,
      agent_config: case params["agent_config"] do
        "" -> nil
        val -> val
      end,
      prompt: case params["prompt"] do
        "" -> nil
        val -> val
      end
    }

    nodes = Enum.map(socket.assigns.dag.nodes, fn n ->
      if n.id == node.id, do: updated_node, else: n
    end)

    dag = %{socket.assigns.dag | nodes: nodes}
    DAG.save(socket.assigns.project_path, dag)
    items = DAG.list_items(dag)

    {:noreply,
     socket
     |> assign(dag: dag, items: items, editing_node: nil)}
  else
    {:noreply, assign(socket, editing_node: nil)}
  end
end

@impl true
def handle_event("cancel_edit", _params, socket) do
  {:noreply, assign(socket, editing_node: nil)}
end
```

**Step 4: Run compilation**

Run: `mix compile`
Expected: Compiles

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: update DAG editor event handlers for node editing"
```

---

## Task 4: Update DAG Editor - Render Template

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`

**Step 1: Update the button from "Add Skill" to "Add Node"**

Find and replace in the render function:
```elixir
<button
  phx-click="add_node"
  phx-target={@myself}
  class="px-3 py-1.5 text-sm rounded bg-blue-600 hover:bg-blue-700 text-white"
>
  + Add Node
</button>
```

**Step 2: Update item rendering to use edit_node**

```elixir
<button
  phx-click="edit_node"
  phx-value-id={item.id}
  phx-target={@myself}
  class="p-2 text-gray-400 hover:text-gray-200"
>
  ✎
</button>
```

**Step 3: Replace skill editor modal with node editor modal**

Replace the entire `<%!-- Skill Editor Modal --%>` section with:

```elixir
<%!-- Node Editor Modal --%>
<div :if={@editing_node} class="absolute inset-0 bg-gray-900/90 flex items-center justify-center">
  <div class="bg-gray-800 rounded-lg border border-gray-700 w-full max-w-xl p-6">
    <h3 class="text-lg font-semibold text-gray-100 mb-4">
      Edit Node
    </h3>
    <form phx-submit="save_node" phx-target={@myself} class="space-y-4">
      <div>
        <label class="block text-sm font-medium text-gray-300 mb-1">Name</label>
        <input
          type="text"
          name="name"
          value={@editing_node.name}
          class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
        />
      </div>
      <div>
        <label class="block text-sm font-medium text-gray-300 mb-1">Description</label>
        <input
          type="text"
          name="description"
          value={@editing_node.description}
          class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
        />
      </div>
      <div>
        <label class="block text-sm font-medium text-gray-300 mb-1">Agent Config</label>
        <select
          name="agent_config"
          class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
        >
          <option value="">None (use defaults)</option>
          <%= for config <- @available_configs do %>
            <option value={config.name} selected={@editing_node.agent_config == config.name}>
              {config.name}
            </option>
          <% end %>
        </select>
      </div>
      <div>
        <label class="block text-sm font-medium text-gray-300 mb-1">Prompt</label>
        <textarea
          name="prompt"
          rows="4"
          placeholder="Task instruction for this node..."
          class="w-full px-3 py-2 bg-gray-700 border border-gray-600 rounded text-gray-100 focus:outline-none focus:border-blue-500"
        >{@editing_node.prompt}</textarea>
      </div>
      <div class="flex justify-end gap-2 pt-2">
        <button
          type="button"
          phx-click="cancel_edit"
          phx-target={@myself}
          class="px-4 py-2 rounded bg-gray-700 hover:bg-gray-600 text-gray-300"
        >
          Cancel
        </button>
        <button
          type="submit"
          class="px-4 py-2 rounded bg-blue-600 hover:bg-blue-700 text-white"
        >
          Save
        </button>
      </div>
    </form>
  </div>
</div>
```

**Step 4: Run compilation and verify**

Run: `mix compile`
Expected: Compiles

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: update DAG editor UI for node editing"
```

---

## Task 5: Clean Up - Remove Unused Code

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/dag_editor.ex`
- Optionally delete: `apps/orchestrator_web/lib/orchestrator_web/skills.ex`

**Step 1: Remove unused event handlers from dag_editor.ex**

Delete these functions:
- `handle_event("add_skill", ...)` (if still present)
- `handle_event("edit_skill", ...)` (if still present)
- `handle_event("update_skill_content", ...)`
- `handle_event("save_skill", ...)`

**Step 2: Run tests to ensure nothing breaks**

Run: `mix test`
Expected: All tests pass

**Step 3: Commit**

```bash
git add -A
git commit -m "refactor: remove unused skill editing code from DAG editor"
```

---

## Task 6: Integration - Wire Up SandboxSupervisor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`

**Step 1: Update spawn functions to accept DAG node data**

The `spawn_lead` already accepts `agent_config` option. Ensure the calling code passes:
- `agent_config` from DAG node
- `initial_message` from DAG node's `prompt` (or user input for lead agents)

This may require changes to where `spawn_lead` is called from (likely dashboard_live.ex or similar).

**Step 2: Verify existing tests still pass**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --trace`
Expected: PASS

**Step 3: Commit if any changes made**

```bash
git add -A
git commit -m "feat: wire DAG node config to sandbox spawning"
```

---

## Task 7: Final Verification

**Step 1: Run all tests**

Run: `mix test`
Expected: All tests pass

**Step 2: Manual verification**

1. Start server: `mix phx.server`
2. Navigate to a project dashboard
3. Click "Edit Pipeline"
4. Add a node, edit it, set agent_config and prompt
5. Save and verify JSON is correct

**Step 3: Commit any final fixes**

```bash
git add -A
git commit -m "chore: final cleanup for unified config"
```

---

## Summary

After completing all tasks:

1. DAG nodes use `agent_config` + `prompt` instead of `skill` file references
2. DAG editor allows selecting agent configs from dropdown
3. DAG editor allows inline prompt editing
4. Per-project skill markdown files are no longer created
5. Clean separation: AgentConfig defines capabilities, DAG Node defines tasks
