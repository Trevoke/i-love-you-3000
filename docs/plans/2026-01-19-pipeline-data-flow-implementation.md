# Pipeline Data Flow Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Enable pipeline nodes to pass output data to subsequent nodes, with fan-out to parallel workers.

**Architecture:** Each node writes output to `.i-love-you-3000/pipeline-outputs/{node-id}.json`. Pipeline executor reads these files and injects context into subsequent node prompts. Fan-out reads bead list and spawns parallel workers.

**Tech Stack:** Elixir/OTP, Phoenix PubSub, existing PipelineExecutor infrastructure

---

## Task 1: Update DAG - Remove Brainstorming Node

**Files:**
- Modify: `apps/orchestrator_web/priv/seed_dag.json`

**Step 1: Update seed_dag.json**

Remove brainstorming node and update edges so write-plan is the first node:

```json
{
  "_comment": "Pipeline starts at write-plan. Brainstorming happens with lead agent before pipeline.",
  "nodes": [
    {"id": "write-plan", "agent_config": "write-plan", "name": "Write Implementation Plan", "description": "Create detailed implementation plan from design"},
    {"id": "prep-image", "agent_config": "prep-image", "name": "Prepare Project Image", "description": "Analyze plan and create project-specific Dockerfile"},
    {"id": "create-beads", "agent_config": "create-beads", "name": "Create Beads", "description": "Break plan into parallelizable bead units"},
    {"id": "worker", "agent_config": "worker", "name": "Execute Bead", "description": "Execute assigned bead with TDD"},
    {"id": "code-review", "agent_config": "code-review", "name": "Code Review", "description": "Review implementation for quality"},
    {"id": "finish-dev", "agent_config": "finish-dev", "name": "Finish Development", "description": "Complete development branch"}
  ],
  "edges": [
    {"from": "write-plan", "to": "prep-image"},
    {"from": "prep-image", "to": "create-beads"},
    {"from": "create-beads", "to": "worker", "fan_out": true},
    {"from": "worker", "to": "code-review", "fan_in": true},
    {"from": "code-review", "to": "finish-dev"},
    {"from": "finish-dev", "to": null}
  ]
}
```

**Step 2: Commit**

```bash
git add apps/orchestrator_web/priv/seed_dag.json
git commit -m "feat(dag): remove brainstorming, pipeline starts at write-plan"
```

---

## Task 2: Add node_outputs to PipelineExecutor State

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write failing test**

```elixir
# In pipeline_executor_test.exs, add to existing describe block or create new one
describe "node_outputs tracking" do
  test "initial state has empty node_outputs" do
    {:ok, pid} = start_executor()
    state = PipelineExecutor.get_state(pid)
    assert state.node_outputs == %{}
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: FAIL with "key :node_outputs not found"

**Step 3: Add node_outputs to struct and get_state**

In `pipeline_executor.ex`:

```elixir
# Add to defstruct (around line 13)
defstruct [
  :project_path,
  :design_doc,
  :run_id,
  :dag,
  :current_node,
  :current_agent_id,
  :supervisor,
  :pubsub,
  :max_workers,
  status: :running,
  completed_nodes: [],
  node_outputs: %{}  # Add this line
]

# Add to get_state public_state map (around line 94)
def handle_call(:get_state, _from, state) do
  public_state = %{
    run_id: state.run_id,
    design_doc: state.design_doc,
    current_node: state.current_node,
    completed_nodes: state.completed_nodes,
    status: state.status,
    max_workers: state.max_workers,
    node_outputs: state.node_outputs  # Add this line
  }
  {:reply, public_state, state}
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline_executor): add node_outputs to state"
```

---

## Task 3: Add Function to Read Node Output File

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write failing test**

```elixir
describe "read_node_output/2" do
  setup do
    test_dir = Path.join(System.tmp_dir!(), "pipeline_test_#{System.unique_integer([:positive])}")
    output_dir = Path.join(test_dir, ".i-love-you-3000/pipeline-outputs")
    File.mkdir_p!(output_dir)

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, output_dir: output_dir}
  end

  test "reads and parses node output JSON", %{project_path: project_path, output_dir: output_dir} do
    File.write!(Path.join(output_dir, "write-plan.json"), ~s({"output_file": "docs/plan.md"}))

    assert {:ok, %{"output_file" => "docs/plan.md"}} =
      PipelineExecutor.read_node_output(project_path, "write-plan")
  end

  test "returns error when file doesn't exist", %{project_path: project_path} do
    assert {:error, :not_found} = PipelineExecutor.read_node_output(project_path, "nonexistent")
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: FAIL with "function read_node_output/2 is undefined"

**Step 3: Implement read_node_output/2**

```elixir
@doc """
Reads the output file for a completed node.
"""
@spec read_node_output(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
def read_node_output(project_path, node_id) do
  path = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs", "#{node_id}.json"])

  case File.read(path) do
    {:ok, content} ->
      case Jason.decode(content) do
        {:ok, data} -> {:ok, data}
        {:error, reason} -> {:error, {:invalid_json, reason}}
      end
    {:error, :enoent} ->
      {:error, :not_found}
    {:error, reason} ->
      {:error, reason}
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline_executor): add read_node_output/2"
```

---

## Task 4: Capture Node Output After Completion

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Update handle_info for successful result**

In the `handle_info` for `type: "result", subtype: "success"`, after the node completes, read its output:

```elixir
@impl true
def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}}, state)
    when agent_id == state.current_agent_id do
  # Agent completed successfully - capture output
  node_outputs = capture_node_output(state)
  state = %{state | node_outputs: node_outputs}

  node = find_node(state.dag, state.current_node)
  edge = find_edge_from(state.dag, state.current_node)

  cond do
    edge && edge.fan_out ->
      handle_fan_out(state)

    requires_checkpoint?(state, node) ->
      PipelineRuns.update(state.project_path, state.run_id, %{status: :paused})
      broadcast_state_change(state, :awaiting_approval)
      {:noreply, %{state | status: :paused}}

    true ->
      send(self(), :advance_to_next_node)
      {:noreply, state}
  end
end

# Add private helper
defp capture_node_output(state) do
  case read_node_output(state.project_path, state.current_node) do
    {:ok, output} ->
      Map.put(state.node_outputs, state.current_node, output)
    {:error, _} ->
      # Node didn't write output - that's okay for some nodes
      state.node_outputs
  end
end
```

**Step 2: Run existing tests**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS (no new tests needed - this integrates with existing flow)

**Step 3: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "feat(pipeline_executor): capture node output after completion"
```

---

## Task 5: Build Context Prompt for Nodes

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Write failing test**

```elixir
describe "build_context_prompt/1" do
  test "builds context with design_doc for first node" do
    state = %{
      design_doc: "docs/designs/feature.md",
      node_outputs: %{},
      current_node: "write-plan"
    }

    context = PipelineExecutor.build_context_prompt(state)

    assert context =~ "Design document: docs/designs/feature.md"
  end

  test "builds context with previous outputs for subsequent nodes" do
    state = %{
      design_doc: "docs/designs/feature.md",
      node_outputs: %{
        "write-plan" => %{"output_file" => "docs/plans/impl.md"}
      },
      current_node: "prep-image"
    }

    context = PipelineExecutor.build_context_prompt(state)

    assert context =~ "Previous step outputs:"
    assert context =~ "write-plan"
    assert context =~ "output_file"
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: FAIL with "function build_context_prompt/1 is undefined"

**Step 3: Implement build_context_prompt/1**

```elixir
@doc """
Builds the context prompt to inject into a node's agent prompt.
"""
@spec build_context_prompt(map()) :: String.t()
def build_context_prompt(state) do
  if map_size(state.node_outputs) == 0 do
    # First node - provide design doc
    """
    [Pipeline context]
    Design document: #{state.design_doc}

    """
  else
    # Subsequent node - provide previous outputs
    outputs_text = state.node_outputs
      |> Enum.map(fn {node_id, output} ->
        "- #{node_id}: #{Jason.encode!(output)}"
      end)
      |> Enum.join("\n")

    """
    [Pipeline context]
    Design document: #{state.design_doc}
    Previous step outputs:
    #{outputs_text}

    """
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline_executor): add build_context_prompt/1"
```

---

## Task 6: Inject Context When Starting Nodes

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Update start_node to include context**

```elixir
defp start_node(state, node_id) do
  node = find_node(state.dag, node_id)
  context = build_context_prompt(state)

  case SandboxSupervisor.spawn_worker(
         state.supervisor,
         project_id: Path.basename(state.project_path),
         codebase_path: state.project_path,
         bead_id: "pipeline-#{state.run_id}-#{node_id}",
         bead_title: node.name,
         agent_config: node.agent_config,
         context_prompt: context,  # Add this
         env: []
       ) do
    {:ok, container} ->
      broadcast_state_change(state, {:node_started, node_id})
      {:ok, container.id}

    {:error, reason} ->
      {:error, reason}
  end
end
```

**Step 2: Update SandboxSupervisor.spawn_worker to handle context_prompt**

In `sandbox_supervisor.ex`, update `handle_call({:spawn_worker, opts}, ...)`:

```elixir
@impl true
def handle_call({:spawn_worker, opts}, _from, state) do
  project_id = Keyword.fetch!(opts, :project_id)

  container = Container.new(
    project_id: project_id,
    codebase_path: Keyword.fetch!(opts, :codebase_path),
    type: :worker,
    bead_id: Keyword.fetch!(opts, :bead_id)
  )

  image = Keyword.get(opts, :image) || ImageManager.image_for_project(project_id)
  context_prompt = Keyword.get(opts, :context_prompt, "")

  prompt = build_worker_prompt(opts, context_prompt)
  # ... rest unchanged
end

# Update build_worker_prompt to accept context
defp build_worker_prompt(opts, context_prompt \\ "") do
  bead_id = Keyword.fetch!(opts, :bead_id)
  bead_title = Keyword.get(opts, :bead_title, "")

  """
  #{context_prompt}You are a worker agent. Your task is to complete bead #{bead_id}: #{bead_title}

  Use the beads CLI to update your progress and mark the bead complete when done.
  If you encounter missing tools, mark the bead as blocked with reason "need image update: <details>".
  """
end
```

**Step 3: Run tests**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --trace`
Expected: PASS

**Step 4: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex
git commit -m "feat: inject pipeline context when starting nodes"
```

---

## Task 7: Update write-plan Agent Config

**Files:**
- Modify: `apps/orchestrator_web/priv/seed_agents/write-plan.json`

**Step 1: Update system_prompt to include output instructions**

```json
{
  "name": "write-plan",
  "type": "worker",
  "skills": ["writing-plans"],
  "requires_approval": false,
  "system_prompt": "You are an implementation plan writer. Your job is to create a detailed, step-by-step implementation plan from a design document.\n\nWhen invoked:\n1. Read the design document path from the pipeline context above\n2. Analyze the design and create a comprehensive implementation plan\n3. Save the plan to docs/plans/YYYY-MM-DD-<feature>-implementation.md\n4. Write your output to .i-love-you-3000/pipeline-outputs/write-plan.json:\n   {\"output_file\": \"docs/plans/YYYY-MM-DD-<feature>-implementation.md\"}\n5. Exit when done"
}
```

**Step 2: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/write-plan.json
git commit -m "feat(write-plan): add pipeline output instructions"
```

---

## Task 8: Update prep-image Agent Config

**Files:**
- Modify: `apps/orchestrator_web/priv/seed_agents/prep-image.json`

**Step 1: Update system_prompt**

```json
{
  "name": "prep-image",
  "type": "worker",
  "skills": [],
  "requires_approval": false,
  "system_prompt": "You are a Docker image preparation agent. Your job is to analyze implementation plans and create project-specific Dockerfiles.\n\nWhen invoked:\n1. Read the implementation plan path from the pipeline context (previous step outputs)\n2. Analyze the plan to identify required tools and dependencies\n3. Create or update .i-love-you-3000/Dockerfile extending FROM orchestrator-agent\n4. Keep the image minimal - only install what's needed\n5. Write your output to .i-love-you-3000/pipeline-outputs/prep-image.json:\n   {\"status\": \"success\", \"dockerfile\": \".i-love-you-3000/Dockerfile\"}\n6. Exit when done\n\nIf you receive a build error, fix the Dockerfile to resolve it."
}
```

**Step 2: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/prep-image.json
git commit -m "feat(prep-image): add pipeline context and output instructions"
```

---

## Task 9: Create create-beads Agent Config

**Files:**
- Create: `apps/orchestrator_web/priv/seed_agents/create-beads.json`

**Step 1: Create the agent config**

```json
{
  "name": "create-beads",
  "type": "worker",
  "skills": ["create-beads"],
  "requires_approval": false,
  "system_prompt": "You are a bead creation agent. Your job is to break an implementation plan into parallelizable work units (beads).\n\nWhen invoked:\n1. Read the implementation plan path from the pipeline context (previous step outputs)\n2. Analyze the plan and identify independent work units\n3. Create beads in .beads/ directory using the bd CLI:\n   - bd create --title \"Task title\" --description \"What to do\"\n4. Set up dependencies between beads where needed:\n   - bd depend <bead-id> <depends-on-id>\n5. Write your output to .i-love-you-3000/pipeline-outputs/create-beads.json:\n   {\"beads\": [\"bd-001\", \"bd-002\", ...]}\n6. Exit when done\n\nCreate small, focused beads. Each should be completable in one coding session."
}
```

**Step 2: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/create-beads.json
git commit -m "feat: add create-beads agent config"
```

---

## Task 10: Implement Fan-Out Logic

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`
- Test: `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

**Step 1: Add active_workers and pending_beads to state**

```elixir
defstruct [
  # ... existing fields ...
  node_outputs: %{},
  active_workers: %{},   # %{bead_id => container_id}
  pending_beads: []      # [bead_id, ...]
]
```

**Step 2: Write test for fan-out**

```elixir
describe "fan-out" do
  test "spawns workers for beads from create-beads output" do
    # This test verifies the fan-out reads beads and spawns workers
    # Will need setup with mock runner
  end
end
```

**Step 3: Implement handle_fan_out**

```elixir
defp handle_fan_out(state) do
  case Map.get(state.node_outputs, state.current_node) do
    %{"beads" => beads} when is_list(beads) and length(beads) > 0 ->
      # Start fan-out with bead list
      Logger.info("Fan-out: #{length(beads)} beads to process")

      # Take up to max_workers beads to start
      {to_start, pending} = Enum.split(beads, state.max_workers)

      # Spawn workers for initial batch
      active_workers = spawn_bead_workers(state, to_start)

      new_state = %{state |
        active_workers: active_workers,
        pending_beads: pending,
        status: :fan_out
      }

      {:noreply, new_state}

    _ ->
      Logger.warning("Fan-out node has no beads output, advancing")
      send(self(), :advance_to_next_node)
      {:noreply, state}
  end
end

defp spawn_bead_workers(state, bead_ids) do
  Enum.reduce(bead_ids, %{}, fn bead_id, acc ->
    case spawn_bead_worker(state, bead_id) do
      {:ok, container_id} -> Map.put(acc, bead_id, container_id)
      {:error, _} -> acc
    end
  end)
end

defp spawn_bead_worker(state, bead_id) do
  context = """
  [Pipeline context]
  Assigned bead: #{bead_id}

  """

  case SandboxSupervisor.spawn_worker(
         state.supervisor,
         project_id: Path.basename(state.project_path),
         codebase_path: state.project_path,
         bead_id: bead_id,
         bead_title: "Execute bead #{bead_id}",
         agent_config: "worker",
         context_prompt: context,
         env: []
       ) do
    {:ok, container} ->
      broadcast_state_change(state, {:worker_started, bead_id})
      {:ok, container.id}
    {:error, reason} ->
      {:error, reason}
  end
end
```

**Step 4: Handle worker completion during fan-out**

```elixir
# Add new handle_info clause for fan-out mode
@impl true
def handle_info({:sandbox_output, agent_id, %{"type" => "result", "subtype" => "success"}},
                %{status: :fan_out} = state) do
  # Find which bead this worker was handling
  case find_bead_by_container(state.active_workers, agent_id) do
    {:ok, bead_id} ->
      handle_bead_completion(state, bead_id, agent_id)
    :error ->
      {:noreply, state}
  end
end

defp find_bead_by_container(active_workers, container_id) do
  case Enum.find(active_workers, fn {_bead, cid} -> cid == container_id end) do
    {bead_id, _} -> {:ok, bead_id}
    nil -> :error
  end
end

defp handle_bead_completion(state, bead_id, container_id) do
  Logger.info("Bead #{bead_id} completed")

  # Remove from active
  active = Map.delete(state.active_workers, bead_id)
  completed = [bead_id | state.completed_nodes]

  # Start next pending bead if any
  {active, pending} = case state.pending_beads do
    [next_bead | rest] ->
      case spawn_bead_worker(state, next_bead) do
        {:ok, new_container_id} ->
          {Map.put(active, next_bead, new_container_id), rest}
        {:error, _} ->
          {active, rest}
      end
    [] ->
      {active, []}
  end

  new_state = %{state |
    active_workers: active,
    pending_beads: pending,
    completed_nodes: completed
  }

  # Check if all beads done
  if map_size(active) == 0 and length(pending) == 0 do
    Logger.info("All beads completed, advancing to next node")
    send(self(), :advance_to_next_node)
    {:noreply, %{new_state | status: :running}}
  else
    {:noreply, new_state}
  end
end
```

**Step 5: Run tests**

Run: `mix test apps/orchestrator/test/orchestrator/pipeline_executor_test.exs --trace`

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex apps/orchestrator/test/orchestrator/pipeline_executor_test.exs
git commit -m "feat(pipeline_executor): implement fan-out for parallel bead execution"
```

---

## Task 11: Create worker Agent Config

**Files:**
- Create: `apps/orchestrator_web/priv/seed_agents/worker.json`

**Step 1: Create the agent config**

```json
{
  "name": "worker",
  "type": "worker",
  "skills": ["test-driven-development"],
  "requires_approval": false,
  "system_prompt": "You are a worker agent executing a bead (work unit).\n\nWhen invoked:\n1. Read your assigned bead ID from the pipeline context above\n2. Use bd CLI to get bead details: bd show <bead-id>\n3. Execute the work described in the bead using TDD\n4. Update progress: bd update <bead-id> --status in-progress\n5. When complete: bd complete <bead-id>\n6. Exit when done\n\nIf you encounter missing tools, use: bd block <bead-id> --reason \"need image update: <details>\""
}
```

**Step 2: Commit**

```bash
git add apps/orchestrator_web/priv/seed_agents/worker.json
git commit -m "feat: add worker agent config for bead execution"
```

---

## Task 12: Ensure pipeline-outputs Directory Exists

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

**Step 1: Create directory in init**

Add to `init/1` after loading DAG:

```elixir
# Ensure pipeline outputs directory exists
outputs_dir = Path.join([project_path, ".i-love-you-3000", "pipeline-outputs"])
File.mkdir_p!(outputs_dir)
```

**Step 2: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/pipeline_executor.ex
git commit -m "feat(pipeline_executor): ensure pipeline-outputs directory exists"
```

---

## Summary

After completing all tasks:

1. **DAG** starts at write-plan (brainstorming removed)
2. **Design doc** is passed to first node via context prompt
3. **Nodes write output** to `.i-love-you-3000/pipeline-outputs/{node-id}.json`
4. **Pipeline reads outputs** and injects into subsequent node prompts
5. **Fan-out** reads bead list and spawns parallel workers (up to max_workers)
6. **Workers** execute beads, pipeline tracks completion and spawns more as slots free up
7. **Fan-in** happens when all beads complete, pipeline advances to code-review

Data flow:
```
UI → design_doc → write-plan → impl_plan.md → prep-image → create-beads → beads[] → workers (parallel) → code-review → finish
```
