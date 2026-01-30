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

  alias Orchestrator.{PipelineExecutor, WorkUnit}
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

  setup do
    # Create a complete test project
    test_dir = Path.join(System.tmp_dir!(), "mt_integration_#{System.unique_integer([:positive])}")

    # Create directory structure
    File.mkdir_p!(Path.join([test_dir, ".i-love-you-3000", "agents"]))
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
      mock_supervisor: mock_sup
    }
  end

  describe "complete missing tool recovery flow" do
    test "detects missing tool from output, updates requirements, and can trigger rebuild", ctx do
      %{project_path: project_path, mock_supervisor: mock_sup} = ctx

      # Start pipeline executor
      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md",
        supervisor: mock_sup,
        pubsub: nil
      )

      # Wait for initial node to start
      Process.sleep(50)

      # Verify initial state and get the run_id for outputs dir
      state = PipelineExecutor.get_state(pid)
      assert state.status == :running
      # Verify the step-1 unit is running
      assert state.units["step-1"].status == :running

      # Compute the run-scoped outputs dir
      outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", state.run_id, "outputs"])

      # Verify supervisor was called to spawn worker
      calls = MockSupervisor.get_calls(mock_sup)
      assert length(calls) == 1
      {call_type, _opts, result} = hd(calls)
      assert call_type == :spawn_worker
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
      detection_result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, state.run_id, "step-1")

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

      # Build work units for a recovery scenario
      failed_unit = %WorkUnit{
        id: "step-1",
        title: "Step 1",
        type: :implement,
        status: :failed,
        blocked_by: [],
        data: %{agent_config: "test-agent"},
        error: "missing_tool: curl"
      }

      image_builder_unit = %WorkUnit{
        id: "image-builder-step-1",
        title: "Rebuild image for step-1",
        type: :implement,
        status: :pending,
        blocked_by: ["step-1"],
        data: %{agent_config: "image-builder"}
      }

      retry_unit = %WorkUnit{
        id: "retry-step-1",
        title: "Retry step-1",
        type: :implement,
        status: :pending,
        blocked_by: ["image-builder-step-1"],
        data: %{agent_config: "test-agent"}
      }

      units = %{
        "step-1" => failed_unit,
        "image-builder-step-1" => image_builder_unit,
        "retry-step-1" => retry_unit
      }

      # Create a completed task to simulate rebuild
      task = Task.async(fn -> :ok end)
      Task.await(task)

      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),
        run_id: "integration-test-run",
        units: units,
        active: %{},
        outputs: %{},
        status: :rebuilding,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        max_agents: 3,
        rebuild_task: task,
        failed_node: "step-1"
      }

      # Simulate successful task completion
      {:noreply, running_state} = PipelineExecutor.test_handle_task_result(
        state,
        task.ref,
        :ok
      )

      # Verify state transitions back to running
      assert running_state.status == :running
      assert running_state.rebuild_task == nil
      assert running_state.failed_node == nil

      # Should receive :schedule_ready (work tree based recovery)
      assert_receive :schedule_ready, 1000
    end

    test "successful rebuild triggers schedule_ready", ctx do
      %{project_path: project_path} = ctx

      # Build recovery work units
      failed_unit = %WorkUnit{
        id: "step-1",
        title: "Step 1",
        type: :implement,
        status: :failed,
        blocked_by: [],
        data: %{agent_config: "test-agent"},
        error: "missing_tool: curl"
      }

      image_builder_unit = %WorkUnit{
        id: "image-builder-step-1",
        title: "Rebuild image",
        type: :implement,
        status: :pending,
        blocked_by: ["step-1"],
        data: %{agent_config: "image-builder"}
      }

      retry_unit = %WorkUnit{
        id: "retry-step-1",
        title: "Retry step-1",
        type: :implement,
        status: :pending,
        blocked_by: ["image-builder-step-1"],
        data: %{agent_config: "test-agent"}
      }

      units = %{
        "step-1" => failed_unit,
        "image-builder-step-1" => image_builder_unit,
        "retry-step-1" => retry_unit
      }

      # Create a completed task
      task = Task.async(fn -> :ok end)
      Task.await(task)

      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),
        run_id: "restart-test-run",
        units: units,
        active: %{},
        outputs: %{},
        status: :rebuilding,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        max_agents: 3,
        rebuild_task: task,
        failed_node: "step-1"
      }

      # Simulate task completion
      {:noreply, new_state} = PipelineExecutor.test_handle_task_result(state, task.ref, :ok)

      assert new_state.status == :running
      assert new_state.rebuild_task == nil
      assert new_state.failed_node == nil

      # Should receive :schedule_ready (work tree based recovery)
      assert_receive :schedule_ready, 1000
    end

    test "failed rebuild transitions to :failed status", ctx do
      %{project_path: project_path} = ctx

      units = %{
        "step-1" => %WorkUnit{
          id: "step-1",
          title: "Step 1",
          type: :implement,
          status: :failed,
          blocked_by: [],
          data: %{agent_config: "test-agent"},
          error: "missing_tool: curl"
        }
      }

      # Create a failed task
      task = Task.async(fn -> {:error, {:max_retries_exceeded, "Docker build failed"}} end)
      Task.await(task)

      state = %PipelineExecutor{
        project_path: project_path,
        supervisor: self(),
        run_id: "fail-test-run",
        units: units,
        active: %{},
        outputs: %{},
        status: :rebuilding,
        pubsub: nil,
        design_doc: "docs/plans/test-design.md",
        max_agents: 3,
        rebuild_task: task,
        failed_node: "step-1"
      }

      # Simulate task completion with error
      {:noreply, new_state} = PipelineExecutor.test_handle_task_result(
        state,
        task.ref,
        {:error, {:max_retries_exceeded, "Docker build failed"}}
      )

      assert new_state.status == :failed
      assert new_state.rebuild_task == nil
      assert new_state.failed_node == nil

      # Should NOT receive :schedule_ready
      refute_receive :schedule_ready, 100
    end
  end

  describe "edge cases" do
    setup ctx do
      run_id = "test-run-edge-cases"
      outputs_dir = Path.join([ctx.project_path, ".i-love-you-3000", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      %{run_id: run_id, outputs_dir: outputs_dir}
    end

    test "handles missing output file gracefully", ctx do
      %{project_path: project_path, run_id: run_id} = ctx

      # No output file exists
      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "nonexistent-node")

      assert result == nil
    end

    test "handles malformed output JSON gracefully", ctx do
      %{project_path: project_path, run_id: run_id, outputs_dir: outputs_dir} = ctx

      # Write malformed JSON
      File.write!(Path.join(outputs_dir, "bad-node.json"), "not valid json {{{")

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "bad-node")

      assert result == nil
    end

    test "handles output without missing_tool error", ctx do
      %{project_path: project_path, run_id: run_id, outputs_dir: outputs_dir} = ctx

      # Write success output
      File.write!(
        Path.join(outputs_dir, "success-node.json"),
        Jason.encode!(%{"status" => "success", "output" => "all good"})
      )

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "success-node")

      assert result == nil
    end

    test "handles missing_tool error without context field", ctx do
      %{project_path: project_path, run_id: run_id, outputs_dir: outputs_dir} = ctx

      File.write!(
        Path.join(outputs_dir, "no-context.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "wget"
          # No "context" field
        })
      )

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "no-context")

      assert {:missing_tool, "wget", ""} = result
    end
  end

  describe "GenServer message handling for successful agent with missing_tool output" do
    test "GenServer receives success message and triggers rebuild when output has missing_tool", ctx do
      %{project_path: project_path, mock_supervisor: mock_sup} = ctx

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
      assert state.units["step-1"].status == :running

      # Compute the run-scoped outputs dir
      outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", state.run_id, "outputs"])

      # Get the container_id that was spawned
      calls = MockSupervisor.get_calls(mock_sup)
      assert [{:spawn_worker, _opts, :ok}] = calls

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
      send(pid, {:sandbox_output, container_id, %{"type" => "result", "subtype" => "success"}})

      # Wait for the GenServer to process the message
      Process.sleep(100)

      # Check the state - should have tree units for rebuild
      new_state = PipelineExecutor.get_state(pid)

      # Original unit should be failed
      assert new_state.units["step-1"].status == :failed

      # Should have image-builder and retry units in the tree
      assert Map.has_key?(new_state.units, "image-builder-step-1"),
        "Expected image-builder-step-1 unit in tree. Units: #{inspect(Map.keys(new_state.units))}"
      assert Map.has_key?(new_state.units, "retry-step-1"),
        "Expected retry-step-1 unit in tree. Units: #{inspect(Map.keys(new_state.units))}"

      builder = new_state.units["image-builder-step-1"]
      assert builder.type == :implement
      assert builder.blocked_by == []

      retry = new_state.units["retry-step-1"]
      assert retry.blocked_by == ["image-builder-step-1"]

      # Verify requirements.txt was updated
      req_content = File.read!(Path.join([project_path, ".i-love-you-3000", "requirements.txt"]))
      assert req_content =~ "bd"

      # Clean up
      GenServer.stop(pid)
    end

    test "GenServer advances normally when output has no missing_tool", ctx do
      %{project_path: project_path, mock_supervisor: mock_sup} = ctx

      {:ok, pid} = PipelineExecutor.start_link(
        project_path: project_path,
        design_doc: "docs/plans/test-design.md",
        supervisor: mock_sup,
        pubsub: nil
      )

      Process.sleep(50)

      state = PipelineExecutor.get_state(pid)
      outputs_dir = Path.join([project_path, ".i-love-you-3000", "runs", state.run_id, "outputs"])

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

      # Should complete (step-1 is the only unit, pipeline should finish)
      new_state = PipelineExecutor.get_state(pid)

      assert new_state.status == :completed,
        "Expected status to be :completed, got #{inspect(new_state.status)}"

      # Verify the unit is completed
      assert new_state.units["step-1"].status == :completed
      assert new_state.rebuild_task == nil

      GenServer.stop(pid)
    end
  end
end
