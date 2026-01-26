defmodule Orchestrator.MissingToolIntegrationTest do
  @moduledoc """
  Integration tests for the missing tool recovery loop.

  These tests verify the complete flow:
  1. Worker fails with missing_tool error
  2. System detects it from output file
  3. System transitions to :rebuilding
  4. Async rebuild task runs
  5. On success, node restarts
  6. On failure, pipeline fails
  """
  use ExUnit.Case, async: false

  alias Orchestrator.PipelineExecutor
  alias Orchestrator.DAG

  @moduletag :integration

  defmodule MockSupervisor do
    @moduledoc "Mock supervisor for testing that records calls and can simulate failures"
    use GenServer

    def start_link(opts \\ []) do
      GenServer.start_link(__MODULE__, opts)
    end

    def init(_opts) do
      {:ok, %{
        calls: [],
        spawn_count: 0,
        fail_on_spawn: nil,  # Set to spawn number to fail on
        containers: %{}  # Track spawned containers by id
      }}
    end

    def set_fail_on_spawn(pid, spawn_number) do
      GenServer.call(pid, {:set_fail_on_spawn, spawn_number})
    end

    def get_calls(pid) do
      GenServer.call(pid, :get_calls)
    end

    def handle_call({:set_fail_on_spawn, n}, _from, state) do
      {:reply, :ok, %{state | fail_on_spawn: n}}
    end

    def handle_call(:get_calls, _from, state) do
      {:reply, Enum.reverse(state.calls), state}
    end

    def handle_call({:spawn_worker, opts}, _from, state) do
      new_count = state.spawn_count + 1

      if state.fail_on_spawn == new_count do
        {:reply, {:error, :simulated_failure}, %{state |
          calls: [{:spawn_worker, opts, :failed} | state.calls],
          spawn_count: new_count
        }}
      else
        container = %Orchestrator.Container{
          id: "container-#{new_count}",
          project_id: Keyword.get(opts, :project_id),
          codebase_path: Keyword.get(opts, :codebase_path),
          current_bead: Keyword.get(opts, :bead_id),
          status: :running,
          type: :worker
        }
        {:reply, {:ok, container}, %{state |
          calls: [{:spawn_worker, opts, :ok} | state.calls],
          spawn_count: new_count,
          containers: Map.put(state.containers, container.id, container)
        }}
      end
    end

    def handle_call({:spawn_image_builder, opts}, _from, state) do
      # Mock image builder - returns a container that will "build"
      container = %Orchestrator.Container{
        id: "image-builder-#{System.unique_integer([:positive])}",
        project_id: Keyword.get(opts, :project_id),
        codebase_path: Keyword.get(opts, :codebase_path),
        current_bead: "image-builder",
        status: :running,
        type: :lead
      }
      {:reply, {:ok, container}, %{state |
        calls: [{:spawn_image_builder, opts, :ok} | state.calls],
        containers: Map.put(state.containers, container.id, container)
      }}
    end

    def handle_call({:get_container, container_id}, _from, state) do
      case Map.get(state.containers, container_id) do
        nil -> {:reply, {:error, :not_found}, state}
        container -> {:reply, {:ok, container}, state}
      end
    end

    # Ignore stop_container calls during cleanup
    def handle_call({:stop_container, _container_id}, _from, state) do
      {:reply, :ok, state}
    end
  end

  defmodule MockImageBuilder do
    @moduledoc "Mock image builder that returns configurable results"

    def build_with_retry(_supervisor, _project_path, _project_name, _opts) do
      # Check if we should succeed or fail
      case Process.get(:mock_build_result, :ok) do
        :ok -> :ok
        {:error, _} = err -> err
      end
    end
  end

  setup do
    # Create a complete test project
    test_dir = Path.join(System.tmp_dir!(), "mt_integration_#{System.unique_integer([:positive])}")

    # Create directory structure
    File.mkdir_p!(Path.join([test_dir, ".i-love-you-3000", "agents"]))
    File.mkdir_p!(Path.join([test_dir, ".i-love-you-3000", "pipeline-outputs"]))
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    # Create a simple DAG
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: nil}
      ]
    }
    DAG.save(test_dir, dag)

    # Create agent config
    File.write!(
      Path.join([test_dir, ".i-love-you-3000", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create requirements.txt
    File.write!(
      Path.join([test_dir, ".i-love-you-3000", "requirements.txt"]),
      "# Requirements\n"
    )

    # Create design doc
    File.write!(
      Path.join(test_dir, "docs/plans/test-design.md"),
      "# Test Design\n\nThis is a test."
    )

    # Start mock supervisor
    {:ok, mock_sup} = MockSupervisor.start_link()

    on_exit(fn ->
      File.rm_rf!(test_dir)
      if Process.alive?(mock_sup), do: GenServer.stop(mock_sup)
    end)

    %{
      project_path: test_dir,
      outputs_dir: Path.join([test_dir, ".i-love-you-3000", "pipeline-outputs"]),
      mock_supervisor: mock_sup
    }
  end

  describe "complete missing tool recovery flow" do
    test "detects missing tool from output, updates requirements, and can trigger rebuild", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir, mock_supervisor: mock_sup} = ctx

      # Start pipeline executor
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md",
        supervisor: mock_sup,
        pubsub: nil
      )

      # Wait for initial node to start
      Process.sleep(50)

      # Verify initial state
      state = PipelineExecutor.get_state(pid)
      assert state.status == :running
      assert state.current_node == "step-1"

      # Verify supervisor was called to spawn worker
      calls = MockSupervisor.get_calls(mock_sup)
      assert length(calls) == 1
      {call_type, opts, result} = hd(calls)
      assert call_type == :spawn_worker
      assert Keyword.get(opts, :project_id) == "mt_integration_#{Path.basename(project_path) |> String.split("_") |> List.last()}"
      assert result == :ok

      # Now simulate the worker failing with missing_tool
      # Write the output file that the worker would have written
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "jq",
          "context" => "Need jq for JSON parsing"
        })
      )

      # Verify detection works
      detection_result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, "step-1")

      assert detection_result == {:missing_tool, "jq", "Need jq for JSON parsing"}

      # Verify requirements.txt gets updated
      req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])
      initial_content = File.read!(req_path)

      PipelineExecutor.handle_missing_tool(
        %{project_path: project_path},
        {:missing_tool, "jq", "Need jq for JSON parsing"}
      )

      updated_content = File.read!(req_path)
      assert updated_content =~ "jq"
      assert updated_content =~ "JSON parsing"
      refute initial_content == updated_content

      GenServer.stop(pid)
    end

    test "full state machine flow: running -> rebuilding -> running (via test helpers)", ctx do
      %{project_path: project_path} = ctx

      alias Orchestrator.ExecutionGraph

      # Create an ExecutionGraph with recovery path already added
      graph = ExecutionGraph.new(template_source: "test")

      failed_node = %ExecutionGraph.Node{
        id: "exec-failed",
        node_type: "step-1",
        agent_config: "test-agent",
        status: :failed,
        error: {:missing_tool, "curl", "HTTP requests"}
      }

      image_builder = %ExecutionGraph.Node{
        id: "exec-image-builder",
        node_type: "image-builder",
        agent_config: "image-builder",
        status: :pending
      }

      retry_node = %ExecutionGraph.Node{
        id: "exec-retry",
        node_type: "step-1",
        agent_config: "test-agent",
        status: :pending
      }

      graph = %{graph |
        nodes: %{
          "exec-failed" => failed_node,
          "exec-image-builder" => image_builder,
          "exec-retry" => retry_node
        },
        edges: [
          %ExecutionGraph.Edge{from: "exec-failed", to: "exec-image-builder"},
          %ExecutionGraph.Edge{from: "exec-image-builder", to: "exec-retry"},
          %ExecutionGraph.Edge{from: "exec-retry", to: nil}
        ],
        root_node: "exec-failed"
      }

      # Use self() as supervisor since we won't actually spawn anything
      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),
        run_id: "integration-test-run",
        graph: graph,
        status: :running,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        node_outputs: %{},
        active_workers: %{},
        pending_beads: [],
        rebuild_task: nil,
        failed_node: nil
      }

      # Step 1: Simulate start_image_rebuild (this spawns a Task)
      {:noreply, rebuilding_state} = PipelineExecutor.start_image_rebuild(state, "curl", "HTTP requests", "exec-failed")

      assert rebuilding_state.status == :rebuilding
      assert rebuilding_state.rebuild_task != nil
      assert rebuilding_state.failed_node == "exec-failed"

      # Kill the actual task since we're going to simulate completion
      Task.shutdown(rebuilding_state.rebuild_task, :brutal_kill)

      # Step 2: Create a fresh task that "succeeds" to simulate completion
      success_task = Task.async(fn -> :ok end)
      Task.await(success_task)

      rebuilding_with_task = %{rebuilding_state | rebuild_task: success_task}

      # Step 3: Simulate successful task completion
      {:noreply, running_state} = PipelineExecutor.test_handle_task_result(
        rebuilding_with_task,
        success_task.ref,
        :ok
      )

      # Verify state transitions back to running
      assert running_state.status == :running
      assert running_state.rebuild_task == nil
      assert running_state.failed_node == nil

      # Should receive :start_next_runnable (graph-based recovery)
      assert_receive :start_next_runnable, 1000
    end

    test "successful rebuild triggers start_next_runnable", ctx do
      %{project_path: project_path} = ctx

      alias Orchestrator.ExecutionGraph

      # Create an ExecutionGraph with recovery path
      graph = ExecutionGraph.new(template_source: "test")

      failed_node = %ExecutionGraph.Node{
        id: "exec-failed",
        node_type: "step-1",
        agent_config: "test-agent",
        status: :failed,
        error: {:missing_tool, "curl", "HTTP requests"}
      }

      image_builder = %ExecutionGraph.Node{
        id: "exec-image-builder",
        node_type: "image-builder",
        agent_config: "image-builder",
        status: :pending
      }

      retry_node = %ExecutionGraph.Node{
        id: "exec-retry",
        node_type: "step-1",
        agent_config: "test-agent",
        status: :pending
      }

      graph = %{graph |
        nodes: %{
          "exec-failed" => failed_node,
          "exec-image-builder" => image_builder,
          "exec-retry" => retry_node
        },
        edges: [
          %ExecutionGraph.Edge{from: "exec-failed", to: "exec-image-builder"},
          %ExecutionGraph.Edge{from: "exec-image-builder", to: "exec-retry"},
          %ExecutionGraph.Edge{from: "exec-retry", to: nil}
        ],
        root_node: "exec-failed"
      }

      # Create a completed task
      task = Task.async(fn -> :ok end)
      Task.await(task)

      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),  # Use self to receive restart message
        run_id: "restart-test-run",
        graph: graph,
        status: :rebuilding,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        node_outputs: %{},
        active_workers: %{},
        pending_beads: [],
        rebuild_task: task,
        failed_node: "exec-failed"
      }

      # Simulate task completion
      {:noreply, new_state} = PipelineExecutor.test_handle_task_result(state, task.ref, :ok)

      assert new_state.status == :running
      assert new_state.rebuild_task == nil
      assert new_state.failed_node == nil

      # Should receive :start_next_runnable (graph-based recovery)
      assert_receive :start_next_runnable, 1000
    end

    test "failed rebuild transitions to :failed status", ctx do
      %{project_path: project_path} = ctx

      alias Orchestrator.ExecutionGraph

      graph = ExecutionGraph.new(template_source: "test")

      # Create a failed task
      task = Task.async(fn -> {:error, {:max_retries_exceeded, "Docker build failed"}} end)
      Task.await(task)

      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),
        run_id: "fail-test-run",
        graph: graph,
        status: :rebuilding,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        node_outputs: %{},
        active_workers: %{},
        pending_beads: [],
        rebuild_task: task,
        failed_node: "exec-step-1"
      }

      # Simulate task completion with error
      {:noreply, new_state} = PipelineExecutor.test_handle_task_result(
        state,
        task.ref,
        {:error, {:max_retries_exceeded, "Docker build failed"}}
      )

      assert new_state.status == :failed
      assert new_state.rebuild_task == nil
      assert new_state.failed_node == nil  # Cleared on failure too

      # Should NOT receive :start_next_runnable
      refute_receive :start_next_runnable, 100
    end
  end

  describe "edge cases" do
    test "handles missing output file gracefully", ctx do
      %{project_path: project_path} = ctx

      # No output file exists
      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, "nonexistent-node")

      assert result == nil
    end

    test "handles malformed output JSON gracefully", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir} = ctx

      # Write malformed JSON
      File.write!(Path.join(outputs_dir, "bad-node.json"), "not valid json {{{")

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, "bad-node")

      assert result == nil
    end

    test "handles output without missing_tool error", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir} = ctx

      # Write success output
      File.write!(
        Path.join(outputs_dir, "success-node.json"),
        Jason.encode!(%{"status" => "success", "output" => "all good"})
      )

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, "success-node")

      assert result == nil
    end

    test "handles missing_tool error without context field", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir} = ctx

      File.write!(
        Path.join(outputs_dir, "no-context.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "wget"
          # No "context" field
        })
      )

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, "no-context")

      assert {:missing_tool, "wget", ""} = result
    end
  end

  describe "GenServer message handling for successful agent with missing_tool output" do
    @moduledoc """
    Tests the critical path: agent exits successfully but its output file contains
    a missing_tool error. The GenServer must detect this and trigger rebuild.

    This is a real GenServer test, not using test helpers.
    """

    test "GenServer receives success message and triggers rebuild when output has missing_tool", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir, mock_supervisor: mock_sup} = ctx

      # Start pipeline executor with mock supervisor
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md",
        supervisor: mock_sup,
        pubsub: nil
      )

      # Wait for initial spawn
      Process.sleep(50)

      state = PipelineExecutor.get_state(pid)
      assert state.status == :running
      assert state.current_node == "step-1"

      # Get the container_id that was spawned
      calls = MockSupervisor.get_calls(mock_sup)
      assert [{:spawn_worker, _opts, :ok}] = calls

      # The container_id is stored in active_nodes
      # The mock returns "container-1" as the first container id

      container_id = "container-1"

      # Write the missing_tool output BEFORE sending the success message
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "bd",
          "context" => "beads CLI required"
        })
      )

      # Send the success message directly to the GenServer
      # This is what the sandbox supervisor broadcasts via PubSub
      send(pid, {:sandbox_output, container_id, %{"type" => "result", "subtype" => "success"}})

      # Wait for the GenServer to process the message
      Process.sleep(100)

      # Check the state - should be rebuilding
      new_state = PipelineExecutor.get_state(pid)

      assert new_state.status == :rebuilding,
        "Expected status to be :rebuilding, got #{inspect(new_state.status)}. " <>
        "The GenServer should detect missing_tool in output and trigger rebuild."

      assert new_state.failed_node == "step-1"
      assert new_state.rebuild_task != nil

      # Verify requirements.txt was updated
      req_content = File.read!(Path.join([project_path, ".i-love-you-3000", "requirements.txt"]))
      assert req_content =~ "bd"

      # Clean up - just stop the GenServer, it will clean up its own task
      GenServer.stop(pid)
    end

    test "GenServer advances normally when output has no missing_tool", ctx do
      %{project_path: project_path, outputs_dir: outputs_dir, mock_supervisor: mock_sup} = ctx

      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md",
        supervisor: mock_sup,
        pubsub: nil
      )

      Process.sleep(50)

      container_id = "container-1"

      # Write normal success output
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{
          "status" => "success",
          "result" => "all good"
        })
      )

      # Send success message
      send(pid, {:sandbox_output, container_id, %{"type" => "result", "subtype" => "success"}})

      Process.sleep(100)

      # Should complete (step-1 is the only node, it goes to nil)
      new_state = PipelineExecutor.get_state(pid)

      # The pipeline should have completed since step-1 -> nil
      assert new_state.status == :completed,
        "Expected status to be :completed, got #{inspect(new_state.status)}"

      assert "step-1" in new_state.completed_nodes
      assert new_state.rebuild_task == nil

      GenServer.stop(pid)
    end
  end
end
