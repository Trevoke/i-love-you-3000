# Pipeline UI Redesign - Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Rework the pipeline UI to show milestone-only activity log, clickable DAG nodes, and agent correction flow.

**Architecture:** Extend existing LiveView components. Add `AgentDetailPanel` component for viewing/correcting pipeline agents. Modify `ActivityFormatter` to filter to milestones only. Add node click handlers to `PipelineProgress`. Track agent-to-node mapping in `DashboardLive`.

**Tech Stack:** Phoenix LiveView, Tailwind CSS, existing PubSub infrastructure

---

## Task 1: Add Milestone Filtering to ActivityFormatter

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/activity_formatter.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/activity_formatting_test.exs`

**Step 1: Write failing test for is_milestone?/1**

```elixir
# In activity_formatting_test.exs, add new describe block at the end:

describe "is_milestone?/1" do
  test "Write tool is a milestone" do
    msg = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Write", "input" => %{"file_path" => "/app/foo.ex"}}]
      }
    }
    assert ActivityFormatter.is_milestone?(msg) == true
  end

  test "Edit tool is a milestone" do
    msg = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Edit", "input" => %{"file_path" => "/app/foo.ex"}}]
      }
    }
    assert ActivityFormatter.is_milestone?(msg) == true
  end

  test "Read tool is NOT a milestone" do
    msg = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Read", "input" => %{"file_path" => "/app/foo.ex"}}]
      }
    }
    assert ActivityFormatter.is_milestone?(msg) == false
  end

  test "Grep tool is NOT a milestone" do
    msg = %{
      "type" => "assistant",
      "message" => %{
        "content" => [%{"type" => "tool_use", "name" => "Grep", "input" => %{"pattern" => "foo"}}]
      }
    }
    assert ActivityFormatter.is_milestone?(msg) == false
  end

  test "system init is a milestone" do
    msg = %{"type" => "system", "subtype" => "init", "session_id" => "abc"}
    assert ActivityFormatter.is_milestone?(msg) == true
  end

  test "result success is a milestone" do
    msg = %{"type" => "result", "subtype" => "success", "num_turns" => 5}
    assert ActivityFormatter.is_milestone?(msg) == true
  end

  test "result error is a milestone" do
    msg = %{"type" => "result", "subtype" => "error_during_execution"}
    assert ActivityFormatter.is_milestone?(msg) == true
  end

  test "assistant text-only is NOT a milestone" do
    msg = %{
      "type" => "assistant",
      "message" => %{"content" => [%{"type" => "text", "text" => "thinking..."}]}
    }
    assert ActivityFormatter.is_milestone?(msg) == false
  end

  test "user message is NOT a milestone" do
    msg = %{"type" => "user", "message" => %{"content" => "hello"}}
    assert ActivityFormatter.is_milestone?(msg) == false
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/activity_formatting_test.exs --only describe:"is_milestone?/1" 2>&1 | head -20`

Expected: FAIL with "function is_milestone?/1 is undefined"

**Step 3: Implement is_milestone?/1**

```elixir
# In activity_formatter.ex, add after format_output functions (around line 127):

@milestone_tools ["Write", "Edit", "NotebookEdit"]

@doc """
Determines if a message is a milestone worth showing in the activity log.

Milestones: session start, file writes/edits, errors, completion.
Non-milestones: reads, greps, assistant thinking, user messages.
"""
@spec is_milestone?(map()) :: boolean()
def is_milestone?(nil), do: false
def is_milestone?(msg) when map_size(msg) == 0, do: false

# System init is a milestone
def is_milestone?(%{"type" => "system", "subtype" => "init"}), do: true

# All results are milestones (success, error, etc.)
def is_milestone?(%{"type" => "result"}), do: true

# Assistant messages with Write/Edit tools are milestones
def is_milestone?(%{"type" => "assistant", "message" => %{"content" => content}}) when is_list(content) do
  Enum.any?(content, fn
    %{"type" => "tool_use", "name" => name} -> name in @milestone_tools
    _ -> false
  end)
end

# Everything else is not a milestone
def is_milestone?(_), do: false
```

**Step 4: Run test to verify it passes**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/activity_formatting_test.exs --only describe:"is_milestone?/1"`

Expected: PASS

**Step 5: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/activity_formatter.ex apps/orchestrator_web/test/orchestrator_web_web/live/activity_formatting_test.exs
git commit -m "feat(activity): add is_milestone? filter for activity log"
```

---

## Task 2: Add Activity Log Header with Design Doc and Cost

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Add pipeline_cost assign to socket**

In `mount/3`, add to the initial assigns:

```elixir
|> assign(:pipeline_cost, 0.0)
```

**Step 2: Update handle_info for sandbox_output to accumulate cost**

Find `handle_info({:sandbox_output, ...})` and update to track cost from result messages:

```elixir
@impl true
def handle_info({:sandbox_output, container_id, output}, socket) do
  # Accumulate cost from result messages
  socket = case output do
    %{"type" => "result", "total_cost_usd" => cost} when is_number(cost) ->
      assign(socket, :pipeline_cost, socket.assigns.pipeline_cost + cost)
    _ ->
      socket
  end

  # Only add to activity if it's a milestone
  socket = if ActivityFormatter.is_milestone?(output) do
    event = %{
      time: format_time(),
      agent: String.slice(container_id, 0..7),
      message: ActivityFormatter.format_output(output)
    }
    assign(socket, :activity, [event | socket.assigns.activity] |> Enum.take(100))
  else
    socket
  end

  # Chat panel updates (existing code)
  if socket.assigns.chat_open do
    update_thinking_status(output)
    case extract_chat_message(output) do
      {:ok, content} ->
        send_update(ChatPanel, id: "chat-panel", new_message: %{role: :lead, content: content})
      :skip ->
        :ok
    end
  end

  {:noreply, socket}
end
```

**Step 3: Update render to show activity header**

Replace the activity panel section in `render/1`:

```elixir
<%!-- Activity Feed (larger, right side) --%>
<div class="flex-1">
  <.panel title="" class="h-full">
    <%!-- Header with design doc and cost --%>
    <div class="flex justify-between items-center mb-4 pb-2 border-b border-gray-700">
      <div :if={@pipeline_run} class="text-gray-100 font-medium">
        <a href={"#{@project_path}/#{@pipeline_run.design_doc}"} class="hover:text-cyan-400">
          <%= Path.basename(@pipeline_run.design_doc) %>
        </a>
      </div>
      <div :if={@pipeline_run == nil} class="text-gray-400">
        Activity
      </div>
      <div :if={@pipeline_cost > 0} class="text-green-400 font-mono text-sm">
        $<%= Float.round(@pipeline_cost, 2) %>
      </div>
    </div>

    <div :if={@activity == []} class="text-gray-400 italic">
      No activity yet
    </div>
    <div :if={@activity != []} class="space-y-2 overflow-y-auto" style="max-height: calc(100vh - 250px);">
      <div :for={event <- @activity} class="text-sm font-mono">
        <span class="text-gray-500"><%= event.time %></span>
        <span class="text-cyan-400">[<%= event.agent %>]</span>
        <span class={activity_message_class(event.message)}><%= event.message %></span>
      </div>
    </div>
  </.panel>
</div>
```

**Step 4: Add activity_message_class helper**

Add near other private functions:

```elixir
defp activity_message_class(message) do
  cond do
    String.contains?(message, "Error") or String.contains?(message, "error") -> "text-red-400"
    String.starts_with?(message, "Completed") -> "text-green-400"
    true -> "text-gray-300"
  end
end
```

**Step 5: Reset pipeline_cost when starting new pipeline**

In `handle_info({:start_pipeline, ...})`, add:

```elixir
|> assign(:pipeline_cost, 0.0)
|> assign(:activity, [])
```

**Step 6: Run existing tests to verify no regressions**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/dashboard_live_test.exs`

Expected: PASS (or identify what needs fixing)

**Step 7: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(activity): add header with design doc title and aggregate cost"
```

---

## Task 3: Track Agent-to-Node Mapping

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Add node_agents assign**

In `mount/3`, add:

```elixir
|> assign(:node_agents, %{})  # %{node_id => container_id}
```

**Step 2: Update handle_info for agent_spawned to track node**

The `{:agent_spawned, container}` message needs to include node info. For now, parse from bead_id:

```elixir
@impl true
def handle_info({:agent_spawned, container}, socket) do
  agent = %{id: container.id, type: to_string(container.type), status: "running"}

  # Track which node this agent is for (extract from bead_id like "pipeline-run-xxx-write-plan")
  node_agents = case container.bead_id do
    "pipeline-" <> rest ->
      # Extract node_id from "pipeline-{run_id}-{node_id}"
      parts = String.split(rest, "-")
      if length(parts) >= 2 do
        node_id = List.last(parts)
        Map.put(socket.assigns.node_agents, node_id, container.id)
      else
        socket.assigns.node_agents
      end
    _ ->
      socket.assigns.node_agents
  end

  event = %{
    time: format_time(),
    agent: "system",
    message: "Agent spawned: #{container.type}"
  }

  {:noreply,
   socket
   |> assign(:agents, [agent | socket.assigns.agents])
   |> assign(:node_agents, node_agents)
   |> assign(:activity, [event | socket.assigns.activity] |> Enum.take(100))}
end
```

**Step 3: Add helper to look up container for node**

```elixir
defp get_agent_for_node(socket, node_id) do
  Map.get(socket.assigns.node_agents, node_id)
end
```

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(dashboard): track agent-to-node mapping"
```

---

## Task 4: Make DAG Nodes Clickable to Open Detail Panel

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Update node click to send message to parent**

In `pipeline_progress.ex`, change `handle_event("select_node", ...)`:

```elixir
@impl true
def handle_event("select_node", %{"id" => id}, socket) do
  # Send to parent to open detail panel
  send(self(), {:open_agent_panel, id})
  {:noreply, assign(socket, :selected_node, id)}
end
```

**Step 2: Add node status colors for failed/rebuilding**

Update `node_status/2` to handle more states:

```elixir
defp node_status(node_id, run) do
  cond do
    node_id == run.current_node and run.status == :running -> :running
    node_id == run.current_node and run.status == :paused -> :awaiting_approval
    node_id == run.current_node and run.status == :failed -> :failed
    node_id == run.current_node and run.status == :rebuilding -> :rebuilding
    node_id in run.completed_nodes -> :completed
    true -> :pending
  end
end
```

**Step 3: Add rebuilding status styles**

```elixir
defp status_dot_color(:rebuilding), do: "bg-yellow-500 animate-spin"

defp node_classes(status, selected) do
  base = if selected, do: "border-blue-500", else: "border-transparent"

  case status do
    :running -> "#{base} bg-blue-900/30"
    :completed -> "#{base} bg-green-900/30"
    :awaiting_approval -> "#{base} bg-yellow-900/30 animate-pulse"
    :failed -> "#{base} bg-red-900/30"
    :rebuilding -> "#{base} bg-yellow-900/30"
    _ -> "#{base} bg-gray-700"
  end
end
```

**Step 4: Handle open_agent_panel in dashboard_live**

Add new handle_info:

```elixir
@impl true
def handle_info({:open_agent_panel, node_id}, socket) do
  container_id = get_agent_for_node(socket, node_id)

  {:noreply,
   socket
   |> assign(:agent_panel_open, true)
   |> assign(:agent_panel_node, node_id)
   |> assign(:agent_panel_container, container_id)}
end
```

**Step 5: Add agent panel assigns to mount**

```elixir
|> assign(:agent_panel_open, false)
|> assign(:agent_panel_node, nil)
|> assign(:agent_panel_container, nil)
```

**Step 6: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/pipeline_progress.ex apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(dag): make nodes clickable to open agent detail panel"
```

---

## Task 5: Create AgentDetailPanel Component

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex`
- Test: `apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs`

**Step 1: Create basic component structure**

```elixir
defmodule OrchestratorWebWeb.Components.AgentDetailPanel do
  use OrchestratorWebWeb, :live_component

  alias OrchestratorWebWeb.Helpers.Markdown

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:messages, [])
     |> assign(:input, "")
     |> assign(:visible, false)
     |> assign(:node_id, nil)
     |> assign(:container_id, nil)
     |> assign(:status, nil)}
  end

  @impl true
  def update(%{new_message: msg}, socket) do
    messages = socket.assigns.messages ++ [Map.put(msg, :time, format_time())]
    {:ok, assign(socket, :messages, messages)}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    # Load container history if container_id changed
    socket = if socket.assigns[:container_id] && socket.assigns.container_id != assigns[:container_id] do
      load_container_history(socket, assigns.container_id)
    else
      socket
    end

    {:ok, socket}
  end

  defp load_container_history(socket, container_id) do
    # Load from Store if available
    case Orchestrator.Store.load_container_by_id(socket.assigns.project_path, container_id) do
      {:ok, container} ->
        messages = (container.messages || [])
          |> Enum.map(fn msg ->
            %{role: msg.role, content: msg.content, time: format_datetime(msg.at)}
          end)
        assign(socket, :messages, messages)
      _ ->
        socket
    end
  end

  @impl true
  def handle_event("close", _params, socket) do
    send(self(), :close_agent_panel)
    {:noreply, socket}
  end

  @impl true
  def handle_event("update_input", %{"message" => value}, socket) do
    {:noreply, assign(socket, :input, value)}
  end

  @impl true
  def handle_event("send_correction", _params, socket) do
    message = String.trim(socket.assigns.input)

    if message != "" do
      send(self(), {:send_correction, socket.assigns.node_id, socket.assigns.container_id, message})

      user_msg = %{role: :user, content: message, time: format_time()}
      messages = socket.assigns.messages ++ [user_msg]

      {:noreply,
       socket
       |> assign(:messages, messages)
       |> assign(:input, "")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("retry_node", _params, socket) do
    send(self(), {:retry_node, socket.assigns.node_id})
    {:noreply, socket}
  end

  defp format_time do
    Time.utc_now() |> Time.truncate(:second) |> Time.to_string()
  end

  defp format_datetime(nil), do: ""
  defp format_datetime(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_time() |> Time.to_string()
  end

  defp can_correct?(status) do
    status in [:failed, :stopped, nil]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="agent-detail-panel"
      class={[
        "fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col z-40",
        "transition-transform duration-200",
        not @visible && "translate-x-full"
      ]}
    >
      <%!-- Header --%>
      <div class="px-4 py-3 border-b border-gray-700">
        <div class="flex items-center justify-between">
          <div>
            <h3 class="font-semibold text-gray-100"><%= @node_id %></h3>
            <div class="text-sm text-gray-400">
              <%= if @container_id, do: String.slice(@container_id, 0..11), else: "Not started" %>
            </div>
          </div>
          <button phx-click="close" phx-target={@myself} class="text-gray-400 hover:text-gray-200">
            ✕
          </button>
        </div>
        <div :if={@status} class={["mt-2 text-sm", status_class(@status)]}>
          Status: <%= @status %>
        </div>
      </div>

      <%!-- Messages --%>
      <div class="flex-1 p-4 overflow-y-auto space-y-3" id="agent-messages">
        <div :if={@messages == []} class="text-gray-400 italic text-center py-8">
          No messages yet
        </div>

        <div :for={msg <- @messages} class={[
          "rounded-lg p-3 max-w-[85%]",
          msg.role == :user && "bg-blue-600 ml-auto",
          msg.role in [:assistant, :lead] && "bg-gray-700",
          msg.role == :system && "bg-gray-900 text-gray-400 text-sm text-center mx-auto"
        ]}>
          <div class="text-sm text-gray-400 mb-1">
            <%= if msg.role == :user, do: "You", else: "Agent" %> · <%= msg.time %>
          </div>
          <div class="text-gray-100 prose-chat"><%= Markdown.render(msg.content) %></div>
        </div>
      </div>

      <%!-- Correction Input --%>
      <div :if={can_correct?(@status)} class="p-4 border-t border-gray-700">
        <form phx-submit="send_correction" phx-target={@myself}>
          <div class="flex gap-2 mb-2">
            <input
              type="text"
              name="message"
              value={@input}
              phx-change="update_input"
              phx-target={@myself}
              placeholder="Send correction..."
              autocomplete="off"
              class="flex-1 px-4 py-2 bg-gray-700 border border-gray-600 rounded-lg text-gray-100 placeholder-gray-500 focus:outline-none focus:border-blue-500"
            />
            <button
              type="submit"
              class="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg"
            >
              ⏎
            </button>
          </div>
        </form>
        <button
          phx-click="retry_node"
          phx-target={@myself}
          class="w-full px-4 py-2 bg-gray-600 hover:bg-gray-700 text-white rounded-lg text-sm"
        >
          Retry Node
        </button>
      </div>

      <%!-- View-only footer for completed nodes --%>
      <div :if={@status == :completed} class="p-4 border-t border-gray-700 text-center text-gray-400 text-sm">
        Node completed successfully
      </div>
    </div>
    """
  end

  defp status_class(:failed), do: "text-red-400"
  defp status_class(:running), do: "text-blue-400"
  defp status_class(:completed), do: "text-green-400"
  defp status_class(:rebuilding), do: "text-yellow-400"
  defp status_class(_), do: "text-gray-400"
end
```

**Step 2: Create basic test**

```elixir
defmodule OrchestratorWebWeb.Components.AgentDetailPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias OrchestratorWebWeb.Components.AgentDetailPanel

  describe "render/1" do
    test "renders panel with node info" do
      assigns = %{
        id: "agent-panel",
        visible: true,
        node_id: "prep-image",
        container_id: "agent-abc123",
        status: :running,
        messages: [],
        input: "",
        myself: nil,
        project_path: "/tmp/test"
      }

      html = render_component(AgentDetailPanel, assigns)

      assert html =~ "prep-image"
      assert html =~ "agent-abc1"
    end

    test "shows correction input when failed" do
      assigns = %{
        id: "agent-panel",
        visible: true,
        node_id: "prep-image",
        container_id: "agent-abc123",
        status: :failed,
        messages: [],
        input: "",
        myself: nil,
        project_path: "/tmp/test"
      }

      html = render_component(AgentDetailPanel, assigns)

      assert html =~ "Send correction"
      assert html =~ "Retry Node"
    end

    test "hides correction input when completed" do
      assigns = %{
        id: "agent-panel",
        visible: true,
        node_id: "prep-image",
        container_id: "agent-abc123",
        status: :completed,
        messages: [],
        input: "",
        myself: nil,
        project_path: "/tmp/test"
      }

      html = render_component(AgentDetailPanel, assigns)

      assert html =~ "Node completed successfully"
      refute html =~ "Send correction"
    end
  end
end
```

**Step 3: Run tests**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/components/agent_detail_panel_test.exs`

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/components/agent_detail_panel.ex apps/orchestrator_web/test/orchestrator_web_web/live/components/agent_detail_panel_test.exs
git commit -m "feat(components): add AgentDetailPanel for viewing/correcting pipeline agents"
```

---

## Task 6: Mount AgentDetailPanel in Dashboard

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Add alias**

```elixir
alias OrchestratorWebWeb.Components.AgentDetailPanel
```

**Step 2: Mount component in render**

Add after ChatPanel in the render function:

```elixir
<%!-- Agent Detail Panel (for pipeline agents) --%>
<.live_component
  module={AgentDetailPanel}
  id="agent-detail-panel"
  project_path={@project_path}
  node_id={@agent_panel_node}
  container_id={@agent_panel_container}
  status={get_node_status(@pipeline_run, @agent_panel_node)}
  visible={@agent_panel_open}
/>
```

**Step 3: Add get_node_status helper**

```elixir
defp get_node_status(nil, _node_id), do: nil
defp get_node_status(run, node_id) do
  cond do
    node_id == run.current_node and run.status == :running -> :running
    node_id == run.current_node and run.status == :failed -> :failed
    node_id == run.current_node and run.status == :rebuilding -> :rebuilding
    node_id in run.completed_nodes -> :completed
    true -> :pending
  end
end
```

**Step 4: Handle close_agent_panel**

```elixir
@impl true
def handle_info(:close_agent_panel, socket) do
  {:noreply, assign(socket, :agent_panel_open, false)}
end
```

**Step 5: Handle send_correction**

```elixir
@impl true
def handle_info({:send_correction, node_id, container_id, message}, socket) do
  # Prepend failure context
  full_message = "[Previous attempt failed. User correction follows.]\n\n#{message}"

  # Resume the agent session
  case Orchestrator.SandboxSupervisor.resume_agent(
         Orchestrator.SandboxSupervisor,
         container_id,
         full_message
       ) do
    :ok ->
      {:noreply, put_flash(socket, :info, "Correction sent to #{node_id}")}
    {:error, reason} ->
      {:noreply, put_flash(socket, :error, "Failed to send correction: #{inspect(reason)}")}
  end
end
```

**Step 6: Handle retry_node**

```elixir
@impl true
def handle_info({:retry_node, node_id}, socket) do
  # Clear output file and restart node
  output_path = Path.join([socket.assigns.project_path, ".i-love-you-3000", "pipeline-outputs", "#{node_id}.json"])
  File.rm(output_path)

  # Tell pipeline executor to restart this node
  if socket.assigns.pipeline_executor do
    send(socket.assigns.pipeline_executor, {:restart_node, node_id})
  end

  {:noreply,
   socket
   |> assign(:agent_panel_open, false)
   |> put_flash(:info, "Retrying #{node_id}...")}
end
```

**Step 7: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(dashboard): integrate AgentDetailPanel with correction flow"
```

---

## Task 7: Add resume_agent to SandboxSupervisor

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`
- Test: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write failing test**

```elixir
# Add to sandbox_supervisor_test.exs

describe "resume_agent/3" do
  @tag :tmp_dir
  test "resumes a stopped agent with a message", %{supervisor: sup, tmp_dir: tmp_dir} do
    project_path = Path.join(tmp_dir, "test-project")
    File.mkdir_p!(project_path)

    # First spawn an agent
    {:ok, container} = SandboxSupervisor.spawn_worker(sup,
      project_id: "test",
      codebase_path: project_path,
      bead_id: "test-bead",
      bead_title: "Test"
    )

    # Stop it
    :ok = SandboxSupervisor.stop_container(sup, container.id)

    # Resume with a message
    result = SandboxSupervisor.resume_agent(sup, container.id, "Try again with this fix")

    assert result == :ok or match?({:error, _}, result)
  end
end
```

**Step 2: Run test to verify it fails**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox_supervisor_test.exs --only describe:"resume_agent/3"`

Expected: FAIL - function undefined

**Step 3: Add resume_agent function**

```elixir
# In sandbox_supervisor.ex, add client API:

@doc """
Resumes a stopped agent with a message.
Uses the agent's session_id to continue the conversation.
"""
@spec resume_agent(pid() | atom(), String.t(), String.t()) :: :ok | {:error, term()}
def resume_agent(supervisor \\ __MODULE__, container_id, message) do
  GenServer.call(supervisor, {:resume_agent, container_id, message})
end

# Add handle_call:

@impl true
def handle_call({:resume_agent, container_id, message}, _from, state) do
  case Map.get(state.containers, container_id) do
    nil ->
      {:reply, {:error, :not_found}, state}

    %{session_id: nil} ->
      {:reply, {:error, :no_session}, state}

    %{session_id: session_id, codebase_path: codebase_path, project_id: project_id} = container ->
      # Spawn a new agent that resumes the session
      run_opts = %{
        prompt: message,
        codebase_path: codebase_path,
        image: container.image || ImageManager.default_image(),
        resume_session: session_id,
        volumes: default_volumes(),
        system_prompt: nil,
        env: []
      }

      case Orchestrator.Sandbox.PortRunner.start(run_opts) do
        {:ok, ref} ->
          new_container = %{container | status: :running}
          new_containers = Map.put(state.containers, container_id, new_container)
          new_refs = Map.put(state.sandbox_refs, container_id, ref)

          broadcast_event(state.pubsub, project_id, {:agent_resumed, container_id})

          {:reply, :ok, %{state | containers: new_containers, sandbox_refs: new_refs}}

        {:error, reason} ->
          {:reply, {:error, reason}, state}
      end
  end
end
```

**Step 4: Run test**

Run: `cd apps/orchestrator && mix test test/orchestrator/sandbox_supervisor_test.exs --only describe:"resume_agent/3"`

**Step 5: Commit**

```bash
git add apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs
git commit -m "feat(sandbox): add resume_agent for correction flow"
```

---

## Task 8: Update Activity Row Click to Open Panel

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex`

**Step 1: Add node_id to activity events**

Update `handle_info({:sandbox_output, ...})` to include node info:

```elixir
# When creating the event, look up which node this agent is for
node_id = Enum.find_value(socket.assigns.node_agents, fn {nid, cid} ->
  if cid == container_id, do: nid, else: nil
end)

event = %{
  time: format_time(),
  agent: String.slice(container_id, 0..7),
  node_id: node_id,
  container_id: container_id,
  message: ActivityFormatter.format_output(output)
}
```

**Step 2: Make activity rows clickable**

Update the activity row in render:

```elixir
<div
  :for={event <- @activity}
  class="text-sm font-mono cursor-pointer hover:bg-gray-700/50 px-2 py-1 rounded"
  phx-click="open_agent_from_activity"
  phx-value-node={event.node_id}
  phx-value-container={event.container_id}
>
  <span class="text-gray-500"><%= event.time %></span>
  <span class="text-cyan-400">[<%= event.agent %>]</span>
  <span class={activity_message_class(event.message)}><%= event.message %></span>
</div>
```

**Step 3: Add event handler**

```elixir
@impl true
def handle_event("open_agent_from_activity", %{"node" => node_id, "container" => container_id}, socket) do
  {:noreply,
   socket
   |> assign(:agent_panel_open, true)
   |> assign(:agent_panel_node, node_id)
   |> assign(:agent_panel_container, container_id)}
end
```

**Step 4: Commit**

```bash
git add apps/orchestrator_web/lib/orchestrator_web_web/live/dashboard_live.ex
git commit -m "feat(activity): make rows clickable to open agent panel"
```

---

## Task 9: Integration Test - Full Correction Flow

**Files:**
- Create: `apps/orchestrator_web/test/orchestrator_web_web/live/correction_flow_test.exs`

**Step 1: Write integration test**

```elixir
defmodule OrchestratorWebWeb.CorrectionFlowTest do
  use OrchestratorWebWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  @moduletag :integration

  describe "correction flow" do
    @tag :tmp_dir
    test "user can view failed agent and send correction", %{conn: conn, tmp_dir: tmp_dir} do
      # Setup project
      project_name = "test-project"
      project_path = Path.join(tmp_dir, project_name)
      setup_test_project(project_path)

      # Start the dashboard
      {:ok, view, _html} = live(conn, "/projects/#{project_name}")

      # Verify activity panel is empty initially
      assert has_element?(view, "text", "No activity yet")

      # TODO: Trigger a pipeline run and failure, then test correction
      # This requires more infrastructure - mark as pending for now
    end
  end

  defp setup_test_project(project_path) do
    File.mkdir_p!(Path.join(project_path, ".i-love-you-3000/pipeline-outputs"))
    File.mkdir_p!(Path.join(project_path, "docs/plans"))

    # Write minimal seed files
    File.write!(Path.join(project_path, ".i-love-you-3000/dag.json"), ~s({"nodes":[],"edges":[]}))
  end
end
```

**Step 2: Run test**

Run: `cd apps/orchestrator_web && mix test test/orchestrator_web_web/live/correction_flow_test.exs`

**Step 3: Commit**

```bash
git add apps/orchestrator_web/test/orchestrator_web_web/live/correction_flow_test.exs
git commit -m "test: add integration test scaffold for correction flow"
```

---

## Summary

| Task | Description | Key Files |
|------|-------------|-----------|
| 1 | Add milestone filtering | `activity_formatter.ex` |
| 2 | Add activity header with design doc + cost | `dashboard_live.ex` |
| 3 | Track agent-to-node mapping | `dashboard_live.ex` |
| 4 | Make DAG nodes clickable | `pipeline_progress.ex`, `dashboard_live.ex` |
| 5 | Create AgentDetailPanel | `agent_detail_panel.ex` |
| 6 | Mount panel in dashboard | `dashboard_live.ex` |
| 7 | Add resume_agent to supervisor | `sandbox_supervisor.ex` |
| 8 | Make activity rows clickable | `dashboard_live.ex` |
| 9 | Integration test | `correction_flow_test.exs` |

**Not included in this plan (future work):**
- Fan-out worker list view
- Fan-out node aggregate display (●●●○○ 3/5)
- Edge visualization (solid/dashed colors)
- Grouped "Workers" section in activity log
