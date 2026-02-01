# Mid-Flight Agent Steering Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Wire up `PortRunner.send_input` so users can inject messages into running pipeline agents from the web UI.

**Architecture:** Three files changed. `SandboxSupervisor` gets a new `steer_agent` API that calls the existing `Runner.send_input` callback. `PipelineDetailLive` routes to `steer_agent` for running containers vs `resume_agent` for stopped ones. `AgentDetailPanel` shows the input form for running agents too.

**Tech Stack:** Elixir, Phoenix LiveView, ExPTY (already in place)

**Design doc:** `docs/plans/2026-01-31-mid-flight-agent-steering-design.md`

---

### Task 1: Add `steer_agent` to SandboxSupervisor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:26-47` (client API section)
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex:312-346` (after `resume_agent` handler)
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`, after the `resume_agent/3` describe block (line 658):

```elixir
describe "steer_agent/3" do
  test "sends input to a running agent", %{supervisor: sup} do
    {:ok, container} =
      SandboxSupervisor.spawn_worker(
        sup,
        project_id: "test",
        codebase_path: "/tmp/code",
        bead_id: "test-bead",
        bead_title: "Test"
      )

    # Set a session_id (simulating init message from Claude)
    state = :sys.get_state(sup)
    container_with_session = %{Map.fetch!(state.containers, container.id) | session_id: "sess-123"}
    :sys.replace_state(sup, fn s ->
      %{s | containers: Map.put(s.containers, container.id, container_with_session)}
    end)

    result = SandboxSupervisor.steer_agent(sup, container.id, "Change direction")
    assert result == :ok

    # Verify the message was sent to the runner
    ref = Map.get(:sys.get_state(sup).sandbox_refs, container.id)
    messages = MockRunner.get_messages(ref)
    assert Enum.any?(messages, fn m -> m["message"] == "Change direction" end)
  end

  test "returns error for non-existent container", %{supervisor: sup} do
    result = SandboxSupervisor.steer_agent(sup, "nonexistent-id", "message")
    assert result == {:error, :not_found}
  end

  test "returns error when no sandbox ref exists (agent already exited)", %{supervisor: sup} do
    {:ok, container} =
      SandboxSupervisor.spawn_worker(
        sup,
        project_id: "test",
        codebase_path: "/tmp/code",
        bead_id: "test-bead",
        bead_title: "Test"
      )

    # Stop the container (removes the sandbox ref)
    :ok = SandboxSupervisor.stop_container(sup, container.id)

    result = SandboxSupervisor.steer_agent(sup, container.id, "message")
    assert result == {:error, :not_running}
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --only "test steer_agent" -v`

Expected: Compilation error — `SandboxSupervisor.steer_agent/3` is undefined.

**Step 3: Add the client API function**

In `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`, after the `resume_agent` API (line 47), add:

```elixir
@doc """
Sends a message to a running agent without stopping it.
The message is injected into the agent's stdin via stream-json format.
"""
@spec steer_agent(pid() | atom(), String.t(), String.t()) :: :ok | {:error, term()}
def steer_agent(server, container_id, message),
  do: GenServer.call(server, {:steer_agent, container_id, message})
```

**Step 4: Add the handle_call implementation**

In `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`, after the `resume_agent` handler (line 346), add:

```elixir
@impl true
def handle_call({:steer_agent, container_id, message}, _from, state) do
  case Map.get(state.containers, container_id) do
    nil ->
      {:reply, {:error, :not_found}, state}

    container ->
      case Map.get(state.sandbox_refs, container_id) do
        nil ->
          {:reply, {:error, :not_running}, state}

        ref ->
          result = state.runner.send_input(ref, message, container.session_id)
          {:reply, result, state}
      end
  end
end
```

**Step 5: Run tests to verify they pass**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs -v`

Expected: All tests pass including the 3 new steer_agent tests.

**Step 6: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "feat: add steer_agent API to SandboxSupervisor

Sends a message to a running agent's stdin without stopping or
restarting it. Uses the existing Runner.send_input callback."
```

---

### Task 2: Route steering vs correction in PipelineDetailLive

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex:462-478`

**Step 1: Write the failing test (manual verification)**

This handler change is a routing decision that depends on container state. The test setup for PipelineDetailLive is heavyweight (requires a running pipeline). We'll verify manually and rely on the existing test infrastructure. The key behavior is:

- Running container → `steer_agent` (no failure prefix)
- Stopped/terminated container → `resume_agent` (with failure prefix, existing behavior)

**Step 2: Modify the handler**

Replace the `handle_info({:send_correction, ...})` handler at line 462-478 of `apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex` with:

```elixir
@impl true
def handle_info({:send_correction, node_id, container_id, message}, socket) do
  result =
    case Orchestrator.SandboxSupervisor.get_container(
           Orchestrator.SandboxSupervisor,
           container_id
         ) do
      {:ok, %{status: :running}} ->
        # Running agent — inject message mid-flight
        Orchestrator.SandboxSupervisor.steer_agent(
          Orchestrator.SandboxSupervisor,
          container_id,
          message
        )

      _ ->
        # Stopped/failed agent — resume with correction context
        full_message = "[Previous attempt failed. User correction follows.]\n\n#{message}"

        Orchestrator.SandboxSupervisor.resume_agent(
          Orchestrator.SandboxSupervisor,
          container_id,
          full_message
        )
    end

  socket =
    case result do
      :ok -> put_flash(socket, :info, "Message sent to #{node_id}")
      {:error, reason} -> put_flash(socket, :error, "Failed to send message: #{inspect(reason)}")
    end

  {:noreply, socket}
end
```

**Step 3: Run existing tests to verify nothing breaks**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/pipeline_list_live_test.exs -v`

Expected: All existing tests pass.

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/pipeline_detail_live.ex
git commit -m "feat: route to steer_agent for running containers

Running agents get mid-flight injection via steer_agent.
Stopped/failed agents get resume_agent with correction context."
```

---

### Task 3: Show input form for running agents in AgentDetailPanel

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex:103-105` (can_correct?), `:159-187` (template)
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs`

**Step 1: Write the failing test**

Add to `apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs`, inside the `describe "render/1"` block (after the "hides correction input when completed" test, line 107):

```elixir
test "shows message input for running agents" do
  html =
    render_component(AgentDetailPanel,
      id: "agent-panel",
      visible: true,
      node_id: "implement-feature",
      container_id: "agent-abc123",
      status: :running,
      messages: [],
      input: "",
      project_path: "/tmp/test"
    )

  assert html =~ "Send message"
  refute html =~ "Retry Node"
end
```

**Step 2: Run test to verify it fails**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs --only "test shows message input for running agents" -v`

Expected: FAIL — `"Send message"` not found (currently running agents don't show any input).

**Step 3: Modify `can_correct?` and update placeholder**

In `apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex`:

Replace `can_correct?` (line 103-105) with:

```elixir
defp can_interact?(status, node_id) do
  node_id != nil and status in [:running, :failed, :stopped, nil]
end
```

Replace the `can_correct?` guard and input section (lines 159-187) with:

```elixir
    <%!-- Message Input (steering for running, correction for failed/stopped) --%>
    <div :if={can_interact?(@status, @node_id)} class="p-4 border-t border-gray-700">
      <form phx-submit="send_correction" phx-target={@myself}>
        <div class="flex gap-2 mb-2">
          <input
            type="text"
            name="message"
            value={@input}
            phx-change="update_input"
            phx-target={@myself}
            placeholder={if @status == :running, do: "Send message...", else: "Send correction..."}
            autocomplete="off"
            class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
          />
          <button
            type="submit"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
          >
            Send
          </button>
        </div>
      </form>
      <button
        :if={@status in [:failed, :stopped, nil]}
        phx-click="retry_node"
        phx-target={@myself}
        class="w-full px-4 py-2 bg-gray-600 hover:bg-gray-700 text-white rounded-lg text-sm"
      >
        Retry Node
      </button>
    </div>
```

Note the two changes from the original:
1. `can_correct?` → `can_interact?` (includes `:running`)
2. Placeholder is dynamic: "Send message..." for running, "Send correction..." for failed/stopped
3. "Retry Node" button only shows for failed/stopped (`:if` guard added), not running

**Step 4: Update the existing test that checks for "Send correction"**

The existing test `"shows correction input when failed"` (line 75) asserts `html =~ "Send correction"`. This still works because the placeholder says "Send correction..." for failed status. Verify it still passes.

**Step 5: Run all panel tests**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix test apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs -v`

Expected: All tests pass including the new one.

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs
git commit -m "feat: show message input for running pipeline agents

Running agents get 'Send message...' placeholder. Failed/stopped
get 'Send correction...' and the Retry button. Completing the
mid-flight steering UI."
```

---

### Task 4: End-to-end manual verification

**Step 1: Start the dev server**

Run: `cd /home/stag/src/projects/i-love-you-3000 && mix phx.server`

**Step 2: Launch a pipeline with a long-running agent**

Start a pipeline that has a multi-step agent (like "write implementation plan"). Navigate to the pipeline detail view.

**Step 3: Click on a running agent node**

The agent detail panel should open. Verify:
- The input field shows with placeholder "Send message..."
- No "Retry Node" button is visible (agent is running)

**Step 4: Send a steering message**

Type a message and press Send. Verify:
- No error flash appears
- The message appears in the panel's message list
- The agent incorporates the message in its ongoing work (check agent output stream)

**Step 5: Verify failed agents still work**

Click on a failed agent. Verify:
- Input shows with placeholder "Send correction..."
- "Retry Node" button is visible
- Sending a correction resumes the agent with failure context
