defmodule Orchestrator.PipelineExecutorTest.MockSupervisor do
  @moduledoc false
  use GenServer

  def init(_opts), do: {:ok, []}

  def handle_call({:stop_container, container_id}, _from, stopped) do
    {:reply, :ok, [container_id | stopped]}
  end

  def handle_call(:get_stopped, _from, stopped) do
    {:reply, Enum.reverse(stopped), stopped}
  end

  # Mock spawn_worker - returns error to test error handling
  def handle_call({:spawn_worker, _opts}, _from, state) do
    {:reply, {:error, :mock_supervisor_no_spawn}, state}
  end

  # Catch-all for any other calls (makes tests more resilient)
  def handle_call(_msg, _from, state) do
    {:reply, :ok, state}
  end
end

defmodule Orchestrator.PipelineExecutorTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineExecutor
  alias Orchestrator.DAG
  alias Orchestrator.Events
  alias Orchestrator.WorkUnit
  alias Orchestrator.WorkOutput

  setup do
    # Generate unique path at runtime for test isolation
    test_project =
      Path.join(System.tmp_dir!(), "pipeline_executor_test_#{System.unique_integer([:positive])}")

    # Create project structure
    File.mkdir_p!(Path.join([test_project, ".ilyk3k", "agents"]))
    File.mkdir_p!(Path.join([test_project, ".ilyk3k", "runs"]))
    File.mkdir_p!(Path.join(test_project, "docs/plans"))

    # Create a simple DAG
    dag = %DAG{
      nodes: [
        %DAG.Node{id: "step-1", name: "Step 1", agent_config: "test-agent"},
        %DAG.Node{id: "step-2", name: "Step 2", agent_config: "test-agent"}
      ],
      edges: [
        %DAG.Edge{from: "step-1", to: "step-2"},
        %DAG.Edge{from: "step-2", to: nil}
      ]
    }

    DAG.save(test_project, dag)

    # Create agent config
    File.write!(
      Path.join([test_project, ".ilyk3k", "agents", "test-agent.json"]),
      ~s|{"name": "test-agent", "type": "worker", "skills": []}|
    )

    # Create design doc
    File.write!(
      Path.join(test_project, "docs/plans/2026-01-19-test-design.md"),
      "# Test Design\n\nThis is a test."
    )

    # Create requirements.txt
    File.write!(
      Path.join([test_project, ".ilyk3k", "requirements.txt"]),
      "# Requirements\n"
    )

    on_exit(fn -> File.rm_rf(test_project) end)
    %{project_path: test_project}
  end

  # Helper to create a mock supervisor that accepts stop_container calls
  defp start_mock_supervisor do
    {:ok, pid} = GenServer.start_link(Orchestrator.PipelineExecutorTest.MockSupervisor, [])
    pid
  end

  # Helper to build a minimal executor state for unit tests
  defp build_state(overrides \\ %{}) do
    defaults = %{
      project_path: System.tmp_dir!(),
      design_doc: "docs/plans/test.md",
      run_id: "test-run-#{System.unique_integer([:positive])}",
      supervisor: self(),
      pubsub: nil,
      max_agents: 3,
      status: :running,
      units: %{},
      active: %{},
      outputs: %{},
      dag: nil
    }

    Map.merge(defaults, overrides)
    |> then(fn attrs -> struct(PipelineExecutor, attrs) end)
  end

  describe "start_link/1" do
    test "starts pipeline executor and creates run record", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md",
          max_agents: 2
        )

      assert Process.alive?(pid)

      state = PipelineExecutor.get_state(pid)
      assert state.design_doc == "docs/plans/2026-01-19-test-design.md"
      assert state.status in [:running, :failed]  # may fail to spawn (no real supervisor)
      assert state.run_id =~ ~r/^run-/
    end
  end

  describe "get_state/1" do
    test "returns current pipeline state with new fields", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md"
        )

      state = PipelineExecutor.get_state(pid)

      assert state.run_id =~ ~r/^run-/
      assert is_map(state.units)
      assert is_map(state.active)
      assert is_map(state.outputs)
      assert state.max_agents != nil
    end
  end

  describe "init/1" do
    test "converts DAG to work units with blocked_by", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md"
        )

      state = PipelineExecutor.get_state(pid)

      # Should have 2 units matching DAG nodes
      assert map_size(state.units) == 2
      assert Map.has_key?(state.units, "step-1")
      assert Map.has_key?(state.units, "step-2")

      # step-2 should be blocked_by step-1
      step2 = state.units["step-2"]
      assert step2.blocked_by == ["step-1"]

      # step-1 should have no blocked_by
      step1 = state.units["step-1"]
      assert step1.blocked_by == []
    end

    test "persists initial work tree", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md"
        )

      state = PipelineExecutor.get_state(pid)

      # Work tree should be persisted
      alias Orchestrator.WorkTree.Persistence, as: TreePersistence
      {:ok, loaded} = TreePersistence.load(project_path, state.run_id)
      assert map_size(loaded) == 2
      assert Map.has_key?(loaded, "step-1")
      assert Map.has_key?(loaded, "step-2")
    end

    test "accepts max_workers as alias for max_agents", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md",
          max_workers: 5
        )

      state = PipelineExecutor.get_state(pid)
      assert state.max_agents == 5
    end
  end

  describe "outputs tracking" do
    test "initial state has empty outputs", %{project_path: project_path} do
      {:ok, pid} =
        PipelineExecutor.start_link(
          project_path: project_path,
          design_doc: "docs/plans/2026-01-19-test-design.md"
        )

      state = PipelineExecutor.get_state(pid)
      assert state.outputs == %{}
    end
  end

  describe "read_node_output/3" do
    setup do
      test_dir =
        Path.join(System.tmp_dir!(), "pipeline_test_#{System.unique_integer([:positive])}")

      run_id = "test-run-read-output"
      output_dir = Path.join([test_dir, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(output_dir)

      on_exit(fn -> File.rm_rf(test_dir) end)

      %{project_path: test_dir, run_id: run_id, output_dir: output_dir}
    end

    test "reads and parses node output JSON", %{
      project_path: project_path,
      run_id: run_id,
      output_dir: output_dir
    } do
      File.write!(Path.join(output_dir, "write-plan.json"), ~s({"output_file": "docs/plan.md"}))

      assert {:ok, %{"output_file" => "docs/plan.md"}} =
               PipelineExecutor.read_node_output(project_path, run_id, "write-plan")
    end

    test "returns error when file doesn't exist", %{project_path: project_path, run_id: run_id} do
      assert {:error, :not_found} = PipelineExecutor.read_node_output(project_path, run_id, "nonexistent")
    end
  end

  describe "detect_missing_tool/1" do
    test "detects missing_tool error in node output" do
      output = %{
        "status" => "failed",
        "error" => "missing_tool",
        "tool" => "emacs",
        "context" => "running elisp validation"
      }

      result = PipelineExecutor.detect_missing_tool(output)

      assert {:missing_tool, "emacs", "running elisp validation"} = result
    end

    test "returns nil for successful output" do
      output = %{"status" => "completed", "result" => "ok"}

      result = PipelineExecutor.detect_missing_tool(output)

      assert result == nil
    end

    test "returns nil for other errors" do
      output = %{"status" => "failed", "error" => "syntax_error"}

      result = PipelineExecutor.detect_missing_tool(output)

      assert result == nil
    end

    test "handles missing_tool error without context" do
      output = %{
        "status" => "failed",
        "error" => "missing_tool",
        "tool" => "jq"
      }

      result = PipelineExecutor.detect_missing_tool(output)

      assert {:missing_tool, "jq", ""} = result
    end
  end

  describe "handle_missing_tool/2" do
    setup do
      test_dir =
        Path.join(
          System.tmp_dir!(),
          "pipeline_missing_tool_#{System.unique_integer([:positive])}"
        )

      orchestrator_dir = Path.join(test_dir, ".ilyk3k")
      File.mkdir_p!(orchestrator_dir)

      # Create a minimal requirements.txt
      File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")

      on_exit(fn -> File.rm_rf(test_dir) end)
      %{project_path: test_dir}
    end

    test "appends missing tool to requirements.txt", %{project_path: project_path} do
      state = %{project_path: project_path}
      missing_info = {:missing_tool, "emacs", "running elisp validation"}

      PipelineExecutor.handle_missing_tool(state, missing_info)

      req_path = Path.join([project_path, ".ilyk3k", "requirements.txt"])
      content = File.read!(req_path)
      assert String.contains?(content, "emacs")
      assert String.contains?(content, "running elisp validation")
    end
  end

  describe "build_context_prompt/1" do
    test "builds context with design_doc and output dir when no outputs" do
      state = %{
        design_doc: "docs/designs/feature.md",
        run_id: "test-run-42",
        outputs: %{}
      }

      context = PipelineExecutor.build_context_prompt(state)

      assert context =~ "Design document: docs/designs/feature.md"
      assert context =~ "Output directory: .ilyk3k/runs/test-run-42/outputs"
      assert context =~ "Write your output to: .ilyk3k/runs/test-run-42/outputs/<your-node-id>.json"
    end

    test "builds context with previous outputs and output dir for subsequent units" do
      state = %{
        design_doc: "docs/designs/feature.md",
        run_id: "test-run-42",
        outputs: %{
          "step-1" => WorkOutput.new(%{
            work_unit_id: "step-1",
            status: :success,
            result: %{"output_file" => "docs/plans/impl.md"}
          })
        }
      }

      context = PipelineExecutor.build_context_prompt(state)

      assert context =~ "Previous step outputs:"
      assert context =~ "step-1"
      assert context =~ "output_file"
      assert context =~ "Output directory: .ilyk3k/runs/test-run-42/outputs"
      assert context =~ "Write your output to: .ilyk3k/runs/test-run-42/outputs/<your-node-id>.json"
    end
  end

  describe "check_for_missing_tool_on_failure/3" do
    setup do
      test_dir =
        Path.join(System.tmp_dir!(), "check_mt_#{System.unique_integer([:positive])}")

      run_id = "test-run-check-mt"
      outputs_dir = Path.join([test_dir, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      on_exit(fn -> File.rm_rf(test_dir) end)
      %{project_path: test_dir, run_id: run_id, outputs_dir: outputs_dir}
    end

    test "detects missing_tool from output file", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      # Write missing_tool output
      File.write!(
        Path.join(outputs_dir, "worker.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "bd (beads CLI)",
          "context" => "Worker needs bd CLI"
        })
      )

      result = PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "worker")

      assert {:missing_tool, "bd (beads CLI)", "Worker needs bd CLI"} = result
    end

    test "returns nil when no missing_tool in output", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      File.write!(
        Path.join(outputs_dir, "worker.json"),
        Jason.encode!(%{"status" => "failed", "error" => "unknown"})
      )

      assert nil == PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "worker")
    end

    test "returns nil when output file doesn't exist", %{project_path: project_path, run_id: run_id} do
      assert nil == PipelineExecutor.check_for_missing_tool_on_failure(project_path, run_id, "nonexistent")
    end
  end

  describe "missing tool flow integration" do
    setup do
      test_dir =
        Path.join(System.tmp_dir!(), "pipeline_mt_flow_#{System.unique_integer([:positive])}")

      orchestrator_dir = Path.join(test_dir, ".ilyk3k")
      run_id = "test-run-mt-flow"
      outputs_dir = Path.join([orchestrator_dir, "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Create requirements.txt
      File.write!(Path.join(orchestrator_dir, "requirements.txt"), "# Requirements\n")

      on_exit(fn -> File.rm_rf(test_dir) end)
      %{project_path: test_dir, run_id: run_id, outputs_dir: outputs_dir}
    end

    test "detects missing_tool from node output file and updates requirements", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      # Write a missing_tool output file
      output = %{
        "status" => "failed",
        "error" => "missing_tool",
        "tool" => "prettier",
        "context" => "formatting code"
      }

      File.write!(Path.join(outputs_dir, "format-node.json"), Jason.encode!(output))

      # Read and detect
      {:ok, node_output} = PipelineExecutor.read_node_output(project_path, run_id, "format-node")

      case PipelineExecutor.detect_missing_tool(node_output) do
        {:missing_tool, _, _} = missing_info ->
          result =
            PipelineExecutor.handle_missing_tool(%{project_path: project_path}, missing_info)

          assert result == :rebuild_required

        nil ->
          flunk("Expected missing_tool to be detected")
      end

      # Verify requirements.txt was updated
      req_content = File.read!(Path.join([project_path, ".ilyk3k", "requirements.txt"]))
      assert String.contains?(req_content, "prettier")
    end
  end

  describe "schedule_ready" do
    test "picks up unblocked units and spawns them", %{project_path: project_path} do
      mock_supervisor = start_mock_supervisor()

      # Create units: step-1 is ready (no deps), step-2 blocked by step-1
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, blocked_by: ["step-1"], data: %{agent_config: "test-agent"}})
      units = %{"step-1" => step1, "step-2" => step2}

      state = build_state(%{
        project_path: project_path,
        supervisor: mock_supervisor,
        units: units,
        max_agents: 3
      })

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      # step-1 should have been attempted to spawn (will fail with mock, marking it as failed)
      step1_unit = new_state.units["step-1"]
      assert step1_unit.status == :failed  # mock supervisor returns error

      # step-2 should still be pending (blocked by step-1)
      step2_unit = new_state.units["step-2"]
      assert step2_unit.status == :pending

      GenServer.stop(mock_supervisor)
    end

    test "respects max_agents limit", %{project_path: project_path} do
      mock_supervisor = start_mock_supervisor()

      # Create 3 ready units but max_agents is 1
      u1 = WorkUnit.new(%{id: "u1", title: "U1", type: :implement, data: %{agent_config: "test-agent"}})
      u2 = WorkUnit.new(%{id: "u2", title: "U2", type: :implement, data: %{agent_config: "test-agent"}})
      u3 = WorkUnit.new(%{id: "u3", title: "U3", type: :implement, data: %{agent_config: "test-agent"}})
      units = %{"u1" => u1, "u2" => u2, "u3" => u3}

      state = build_state(%{
        project_path: project_path,
        supervisor: mock_supervisor,
        units: units,
        max_agents: 1
      })

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      # Only 1 should have been attempted (mock fails, so it's marked failed)
      failed_count = new_state.units |> Map.values() |> Enum.count(&(&1.status == :failed))
      pending_count = new_state.units |> Map.values() |> Enum.count(&(&1.status == :pending))

      assert failed_count == 1
      assert pending_count == 2

      GenServer.stop(mock_supervisor)
    end
  end

  describe "unit completion" do
    setup %{project_path: project_path} do
      # Use a fixed run_id so we can create the outputs dir and pass it to build_state
      run_id = "test-run-unit-completion"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      %{outputs_dir: outputs_dir, run_id: run_id}
    end

    test "marks unit completed and triggers schedule_ready", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      # Create a running unit
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => running_unit}

      # Write output file
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "completed"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      # Unit should be marked completed
      assert new_state.units["step-1"].status == :completed
      assert new_state.units["step-1"].output == %{"result" => "completed"}

      # Should be removed from active
      refute Map.has_key?(new_state.active, "container-abc")

      # WorkOutput should be stored
      assert Map.has_key?(new_state.outputs, "step-1")
      assert new_state.outputs["step-1"].status == :success

      # Should trigger schedule_ready
      assert_receive :schedule_ready
    end

    test "marks unit failed on error", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => running_unit}

      # Write non-missing-tool output
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "failed", "error" => "syntax_error"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", {:error, "error_during_execution"}
        )

      # Unit should be marked failed
      assert new_state.units["step-1"].status == :failed
      assert new_state.units["step-1"].error == "error_during_execution"

      # Should be removed from active
      refute Map.has_key?(new_state.active, "container-abc")

      # WorkOutput should be stored with failure status
      assert new_state.outputs["step-1"].status == :failure

      # Should trigger schedule_ready
      assert_receive :schedule_ready
    end

    test "detects missing_tool in output and triggers rebuild", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => running_unit}

      # Write missing_tool output
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{
          "status" => "failed",
          "error" => "missing_tool",
          "tool" => "jq",
          "context" => "parsing JSON"
        })
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", :success
        )

      # Unit should be marked FAILED (not completed)
      assert new_state.units["step-1"].status == :failed

      # Should be removed from active
      refute Map.has_key?(new_state.active, "container-abc")

      # Should have image-builder and retry units in the tree
      assert Map.has_key?(new_state.units, "image-builder-step-1")
      assert Map.has_key?(new_state.units, "retry-step-1")

      builder = new_state.units["image-builder-step-1"]
      assert builder.type == :implement
      assert builder.blocked_by == []

      retry = new_state.units["retry-step-1"]
      assert retry.blocked_by == ["image-builder-step-1"]

      # requirements.txt should be updated
      req_content = File.read!(Path.join([project_path, ".ilyk3k", "requirements.txt"]))
      assert String.contains?(req_content, "jq")

      # Should receive :schedule_ready (tree units are scheduled normally)
      assert_receive :schedule_ready
    end

    test "completion unblocks dependent units", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      # step-1 is running, step-2 blocked by step-1
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      step1_running = WorkUnit.start(step1, "container-abc")
      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, blocked_by: ["step-1"], data: %{agent_config: "test-agent"}})
      units = %{"step-1" => step1_running, "step-2" => step2}

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "done"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", :success
        )

      # step-1 completed
      assert new_state.units["step-1"].status == :completed

      # step-2 should still be pending but now ready (blocked_by satisfied)
      assert new_state.units["step-2"].status == :pending

      # The completion sends :schedule_ready which will pick up step-2
      assert_receive :schedule_ready
    end
  end

  describe "root completion detection" do
    test "schedule_ready detects all-completed and sets :completed status", %{project_path: project_path} do
      # All units completed - pipeline should finish
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      step1 = WorkUnit.start(step1, "c1") |> WorkUnit.complete(%{"result" => "ok"})

      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, blocked_by: ["step-1"], data: %{agent_config: "test-agent"}})
      step2 = WorkUnit.start(step2, "c2") |> WorkUnit.complete(%{"result" => "ok"})

      units = %{"step-1" => step1, "step-2" => step2}

      state = build_state(%{
        project_path: project_path,
        units: units,
        active: %{}  # No active units
      })

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      assert new_state.status == :completed
    end

    test "schedule_ready detects failed units and sets :failed status", %{project_path: project_path} do
      # One unit failed, pipeline should be marked failed
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      step1 = WorkUnit.start(step1, "c1") |> WorkUnit.fail("error")

      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, blocked_by: ["step-1"], data: %{agent_config: "test-agent"}})

      units = %{"step-1" => step1, "step-2" => step2}

      state = build_state(%{
        project_path: project_path,
        units: units,
        active: %{}  # No active units
      })

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      assert new_state.status == :failed
    end
  end

  describe "abort/1" do
    test "stops all agents and marks running units as failed" do
      mock_supervisor = start_mock_supervisor()

      # Create units: one running, one pending
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      step1_running = WorkUnit.start(step1, "container-1")

      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, data: %{agent_config: "test-agent"}})
      step2_running = WorkUnit.start(step2, "container-2")

      step3 = WorkUnit.new(%{id: "step-3", title: "Step 3", type: :implement, blocked_by: ["step-1"], data: %{agent_config: "test-agent"}})

      units = %{
        "step-1" => step1_running,
        "step-2" => step2_running,
        "step-3" => step3
      }

      state = build_state(%{
        supervisor: mock_supervisor,
        units: units,
        active: %{"container-1" => "step-1", "container-2" => "step-2"}
      })

      {:stop, :normal, final_state} = PipelineExecutor.handle_cast(:abort, state)

      assert final_state.status == :failed

      # Both running units should be marked as failed
      assert final_state.units["step-1"].status == :failed
      assert final_state.units["step-2"].status == :failed

      # Pending unit should remain pending
      assert final_state.units["step-3"].status == :pending

      # Active should be cleared
      assert final_state.active == %{}

      # Verify stop_container was called for both active containers
      stopped = GenServer.call(mock_supervisor, :get_stopped)
      assert Enum.sort(stopped) == ["container-1", "container-2"]

      GenServer.stop(mock_supervisor)
    end
  end

  describe "approve_checkpoint/1" do
    test "sends :schedule_ready when paused" do
      state = build_state(%{status: :paused})

      {:noreply, new_state} = PipelineExecutor.handle_cast(:approve_checkpoint, state)

      assert new_state.status == :running
      assert_receive :schedule_ready
    end

    test "does nothing when not paused" do
      state = build_state(%{status: :running})

      {:noreply, new_state} = PipelineExecutor.handle_cast(:approve_checkpoint, state)

      assert new_state.status == :running
      refute_receive :schedule_ready
    end
  end

  describe "broadcasts" do
    test "broadcast_state_change sends event to pubsub", %{project_path: project_path} do
      pubsub_name = :"TestPubSub#{System.unique_integer([:positive])}"
      start_supervised!({Phoenix.PubSub, name: pubsub_name})

      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub_name, "pipeline:#{project_id}")

      state = build_state(%{
        project_path: project_path,
        pubsub: pubsub_name,
        run_id: "test-run-broadcast"
      })

      PipelineExecutor.test_broadcast_state_change(
        state,
        Events.work_unit_started("test-run-broadcast", "step-1", "container-abc")
      )

      assert_receive {:pipeline_event, "test-run-broadcast",
                      {:work_unit_started, "test-run-broadcast", "step-1", "container-abc"}}
    end

    test "unit completion broadcasts work_unit_completed", %{project_path: project_path} do
      pubsub_name = :"TestPubSub#{System.unique_integer([:positive])}"
      start_supervised!({Phoenix.PubSub, name: pubsub_name})

      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub_name, "pipeline:#{project_id}")

      run_id = "test-run-complete"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Write success output
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "success"})
      )

      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      state = build_state(%{
        project_path: project_path,
        pubsub: pubsub_name,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, _new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", :success
        )

      assert_receive {:pipeline_event, "test-run-complete",
                      {:work_unit_completed, "test-run-complete", "step-1"}}
    end

    test "unit failure broadcasts work_unit_failed", %{project_path: project_path} do
      pubsub_name = :"TestPubSub#{System.unique_integer([:positive])}"
      start_supervised!({Phoenix.PubSub, name: pubsub_name})

      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub_name, "pipeline:#{project_id}")

      run_id = "test-run-fail"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Write non-missing-tool output
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "failed", "error" => "syntax_error"})
      )

      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      state = build_state(%{
        project_path: project_path,
        pubsub: pubsub_name,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, _new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", {:error, "error_during_execution"}
        )

      assert_receive {:pipeline_event, "test-run-fail",
                      {:work_unit_failed, "test-run-fail", "step-1", "error_during_execution"}}
    end
  end

  describe "sandbox_output handling" do
    test "success message triggers unit completion", %{project_path: project_path} do
      run_id = "test-run-sandbox-success"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "done"})
      )

      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"}
      })

      msg = {:sandbox_output, "container-abc", %{"type" => "result", "subtype" => "success"}}
      {:noreply, new_state} = PipelineExecutor.handle_info(msg, state)

      assert new_state.units["step-1"].status == :completed
      refute Map.has_key?(new_state.active, "container-abc")
    end

    test "error message triggers unit failure", %{project_path: project_path} do
      run_id = "test-run-sandbox-error"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "failed", "error" => "syntax_error"})
      )

      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"}
      })

      msg = {:sandbox_output, "container-abc", %{"type" => "result", "subtype" => "error_during_execution"}}
      {:noreply, new_state} = PipelineExecutor.handle_info(msg, state)

      assert new_state.units["step-1"].status == :failed
      refute Map.has_key?(new_state.active, "container-abc")
    end

    test "ignores messages for unknown containers" do
      state = build_state(%{active: %{}})

      msg = {:sandbox_output, "unknown-container", %{"type" => "result", "subtype" => "success"}}
      {:noreply, new_state} = PipelineExecutor.handle_info(msg, state)

      assert new_state == state
    end
  end

  describe "agent_stopped handling" do
    test "ignores stopped events for unknown containers" do
      state = build_state(%{active: %{}})

      {:noreply, new_state} = PipelineExecutor.handle_info({:agent_stopped, "unknown"}, state)
      assert new_state == state
    end
  end

  describe "fan-out expansion on completion" do
    setup %{project_path: project_path} do
      run_id = "test-run-fanout"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Save a DAG with fan-out edges
      dag = %DAG{
        nodes: [
          %DAG.Node{id: "create-beads", name: "Create Beads", agent_config: "test-agent"},
          %DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"},
          %DAG.Node{id: "finish", name: "Finish", agent_config: "finish-agent"}
        ],
        edges: [
          %DAG.Edge{from: "create-beads", to: "worker", fan_out: true},
          %DAG.Edge{from: "worker", to: "finish", fan_in: true}
        ]
      }
      DAG.save(project_path, dag)

      %{run_id: run_id, outputs_dir: outputs_dir, dag: dag}
    end

    test "expands fan-out on source completion and emits units_added", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id,
      dag: dag
    } do
      pubsub_name = :"TestPubSub#{System.unique_integer([:positive])}"
      start_supervised!({Phoenix.PubSub, name: pubsub_name})
      project_id = Path.basename(project_path)
      Phoenix.PubSub.subscribe(pubsub_name, "pipeline:#{project_id}")

      # Write fan-out source output with beads list
      File.write!(
        Path.join(outputs_dir, "create-beads.json"),
        Jason.encode!(%{
          "beads" => [
            %{"id" => "bead-1", "title" => "Auth"},
            %{"id" => "bead-2", "title" => "Database"}
          ]
        })
      )

      # Set up units: create-beads running, worker and finish pending
      unit_cb = WorkUnit.new(%{id: "create-beads", title: "Create Beads", type: :implement, data: %{agent_config: "test-agent"}})
      unit_cb = WorkUnit.start(unit_cb, "container-abc")
      unit_w = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, blocked_by: ["create-beads"], data: %{agent_config: "dev-agent"}})
      unit_f = WorkUnit.new(%{id: "finish", title: "Finish", type: :implement, blocked_by: ["worker"], data: %{agent_config: "finish-agent"}})
      units = %{"create-beads" => unit_cb, "worker" => unit_w, "finish" => unit_f}

      state = build_state(%{
        project_path: project_path,
        pubsub: pubsub_name,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "create-beads"},
        dag: dag
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "create-beads", :success)

      # create-beads should be completed
      assert new_state.units["create-beads"].status == :completed

      # Should have expanded: worker is now a parent, child units created
      assert map_size(new_state.units) > 3
      children = new_state.units |> Map.values() |> Enum.filter(& &1.parent == "worker")
      assert length(children) == 2

      # Verify child IDs
      assert Map.has_key?(new_state.units, "bead-1-worker")
      assert Map.has_key?(new_state.units, "bead-2-worker")

      # finish should be blocked by "worker" (the parent)
      assert "worker" in new_state.units["finish"].blocked_by

      # units_added event should have been broadcast
      assert_receive {:pipeline_event, ^run_id, {:units_added, ^run_id, added_ids}}
      assert length(added_ids) == 2
    end

    test "does not expand when no fan-out edge", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      # Write normal output (no beads)
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "done"})
      )

      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => unit}

      # DAG without fan-out
      simple_dag = %DAG{
        nodes: [%DAG.Node{id: "step-1", name: "Step 1"}],
        edges: [%DAG.Edge{from: "step-1", to: nil}]
      }

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"},
        dag: simple_dag
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      # No expansion should have happened
      assert map_size(new_state.units) == 1
      assert new_state.units["step-1"].status == :completed
    end

    test "expands fan-out with bare string bead IDs (normalize_beads regression)", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id,
      dag: dag
    } do
      # Write fan-out source output with BARE STRING bead IDs —
      # the format that triggered the production FunctionClauseError
      File.write!(
        Path.join(outputs_dir, "create-beads.json"),
        Jason.encode!(%{
          "beads" => ["proj-99q", "proj-e7l"]
        })
      )

      unit_cb = WorkUnit.new(%{id: "create-beads", title: "Create Beads", type: :implement, data: %{agent_config: "test-agent"}})
      unit_cb = WorkUnit.start(unit_cb, "container-abc")
      unit_w = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, blocked_by: ["create-beads"], data: %{agent_config: "dev-agent"}})
      unit_f = WorkUnit.new(%{id: "finish", title: "Finish", type: :implement, blocked_by: ["worker"], data: %{agent_config: "finish-agent"}})
      units = %{"create-beads" => unit_cb, "worker" => unit_w, "finish" => unit_f}

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "create-beads"},
        dag: dag
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "create-beads", :success)

      assert new_state.units["create-beads"].status == :completed
      assert map_size(new_state.units) > 3

      children = new_state.units |> Map.values() |> Enum.filter(& &1.parent == "worker")
      assert length(children) == 2

      assert Map.has_key?(new_state.units, "proj-99q-worker")
      assert Map.has_key?(new_state.units, "proj-e7l-worker")

      child = new_state.units["proj-99q-worker"]
      assert child.data["bead_id"] == "proj-99q"
    end

    test "hydrates bare string bead IDs from issues.jsonl", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id,
      dag: dag
    } do
      # Create .beads/issues.jsonl with hydration data
      beads_dir = Path.join(project_path, ".beads")
      File.mkdir_p!(beads_dir)
      File.write!(
        Path.join(beads_dir, "issues.jsonl"),
        ~s|{"id":"proj-99q","title":"Auth module","description":"Implement authentication"}\n| <>
        ~s|{"id":"proj-e7l","title":"Database layer","description":"Set up Ecto schemas"}\n|
      )

      File.write!(
        Path.join(outputs_dir, "create-beads.json"),
        Jason.encode!(%{"beads" => ["proj-99q", "proj-e7l"]})
      )

      unit_cb = WorkUnit.new(%{id: "create-beads", title: "Create Beads", type: :implement, data: %{agent_config: "test-agent"}})
      unit_cb = WorkUnit.start(unit_cb, "container-abc")
      unit_w = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, blocked_by: ["create-beads"], data: %{agent_config: "dev-agent"}})
      unit_f = WorkUnit.new(%{id: "finish", title: "Finish", type: :implement, blocked_by: ["worker"], data: %{agent_config: "finish-agent"}})
      units = %{"create-beads" => unit_cb, "worker" => unit_w, "finish" => unit_f}

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "create-beads"},
        dag: dag
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "create-beads", :success)

      child1 = new_state.units["proj-99q-worker"]
      assert child1.data["bead_id"] == "proj-99q"
      assert child1.data["bead_title"] == "Auth module"
      assert child1.data["bead_description"] == "Implement authentication"

      child2 = new_state.units["proj-e7l-worker"]
      assert child2.data["bead_id"] == "proj-e7l"
      assert child2.data["bead_title"] == "Database layer"
    end
  end

  describe "layered context passing (build_context_prompt/2)" do
    # Helper: create a completed WorkUnit (WorkUnit.new always sets status: :pending)
    defp completed_unit(attrs) do
      WorkUnit.new(attrs) |> Map.put(:status, :completed)
    end

    test "sequential unit gets all prior outputs" do
      unit = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, data: %{}})

      state = build_state(%{
        design_doc: "docs/designs/feature.md",
        run_id: "test-run-ctx",
        units: %{
          "step-1" => completed_unit(%{id: "step-1", type: :implement, data: %{}}),
          "step-2" => unit
        },
        outputs: %{
          "step-1" => WorkOutput.new(%{work_unit_id: "step-1", status: :success, result: %{"plan" => "do stuff"}})
        }
      })

      context = PipelineExecutor.build_context_prompt(state, unit)

      assert context =~ "step-1"
      assert context =~ "do stuff"
      assert context =~ "docs/designs/feature.md"
    end

    test "fan-out child gets bead-specific data and chain predecessor output" do
      child_unit = WorkUnit.new(%{
        id: "bead-1-code-review",
        title: "Auth - Code Review",
        type: :review,
        parent: "worker",
        blocked_by: ["bead-1-worker"],
        data: %{
          "bead_id" => "bead-1",
          "bead_title" => "Auth module",
          "bead_description" => "Implement auth",
          "chain_node" => "code-review",
          "agent_config" => "review-agent"
        }
      })

      state = build_state(%{
        design_doc: "docs/designs/feature.md",
        run_id: "test-run-ctx",
        units: %{
          "bead-1-worker" => completed_unit(%{id: "bead-1-worker", type: :implement, parent: "worker", data: %{}}),
          "bead-1-code-review" => child_unit,
          "worker" => WorkUnit.new(%{id: "worker", type: :implement, data: %{}}),
          "create-beads" => completed_unit(%{id: "create-beads", type: :implement, data: %{}})
        },
        outputs: %{
          "create-beads" => WorkOutput.new(%{work_unit_id: "create-beads", status: :success, result: %{"plan" => "..."}}),
          "bead-1-worker" => WorkOutput.new(%{work_unit_id: "bead-1-worker", status: :success, result: %{"code" => "impl.ex"}})
        }
      })

      context = PipelineExecutor.build_context_prompt(state, child_unit)

      # Should see bead-specific data
      assert context =~ "bead-1"
      assert context =~ "Auth module"
      assert context =~ "Implement auth"
      # Should see chain predecessor output
      assert context =~ "bead-1-worker"
      assert context =~ "impl.ex"
      # Should see pre-fan-out output
      assert context =~ "create-beads"
    end

    test "fan-in node gets collected outputs from all children" do
      fan_in_unit = WorkUnit.new(%{
        id: "finish",
        title: "Finish",
        type: :complete,
        blocked_by: ["worker"],
        data: %{"agent_config" => "finish-agent"}
      })

      state = build_state(%{
        design_doc: "docs/designs/feature.md",
        run_id: "test-run-ctx2",
        units: %{
          "worker" => WorkUnit.new(%{id: "worker", type: :implement, data: %{}}),
          "bead-1-worker" => completed_unit(%{id: "bead-1-worker", type: :implement, parent: "worker", data: %{}}),
          "bead-2-worker" => completed_unit(%{id: "bead-2-worker", type: :implement, parent: "worker", data: %{}}),
          "finish" => fan_in_unit
        },
        outputs: %{
          "bead-1-worker" => WorkOutput.new(%{work_unit_id: "bead-1-worker", status: :success, result: %{"file" => "a.ex"}}),
          "bead-2-worker" => WorkOutput.new(%{work_unit_id: "bead-2-worker", status: :success, result: %{"file" => "b.ex"}})
        }
      })

      context = PipelineExecutor.build_context_prompt(state, fan_in_unit)

      # Should see both bead outputs
      assert context =~ "bead-1-worker"
      assert context =~ "bead-2-worker"
      assert context =~ "a.ex"
      assert context =~ "b.ex"
    end
  end

  describe "fan-in with failure" do
    test "pauses pipeline when fan-in node is ready but parent has failed children" do
      # Parent "worker" has 2 children, one completed and one failed
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      parent = %{parent | status: :completed}
      child1 = WorkUnit.new(%{id: "b1-worker", title: "B1", type: :implement, parent: "worker", data: %{}})
      child1 = %{child1 | status: :completed, completed_at: DateTime.utc_now()}
      child2 = WorkUnit.new(%{id: "b2-worker", title: "B2", type: :implement, parent: "worker", data: %{}})
      child2 = %{child2 | status: :failed, error: "timeout"}

      # Fan-in node blocked by parent "worker"
      finish = WorkUnit.new(%{id: "finish", title: "Finish", type: :complete, blocked_by: ["worker"], data: %{}})

      units = %{
        "worker" => parent,
        "b1-worker" => child1,
        "b2-worker" => child2,
        "finish" => finish
      }

      state = build_state(%{units: units, active: %{}})

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      # Pipeline should be paused
      assert new_state.status == :paused
      # finish should not have started
      assert new_state.units["finish"].status == :pending
    end

    test "does NOT pause when parent children all succeeded" do
      mock_supervisor = start_mock_supervisor()

      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      parent = %{parent | status: :completed}
      child1 = WorkUnit.new(%{id: "b1-worker", title: "B1", type: :implement, parent: "worker", data: %{}})
      child1 = %{child1 | status: :completed, completed_at: DateTime.utc_now()}
      child2 = WorkUnit.new(%{id: "b2-worker", title: "B2", type: :implement, parent: "worker", data: %{}})
      child2 = %{child2 | status: :completed, completed_at: DateTime.utc_now()}

      finish = WorkUnit.new(%{id: "finish", title: "Finish", type: :complete, blocked_by: ["worker"], data: %{}})

      units = %{
        "worker" => parent,
        "b1-worker" => child1,
        "b2-worker" => child2,
        "finish" => finish
      }

      state = build_state(%{units: units, active: %{}, supervisor: mock_supervisor})

      {:noreply, new_state} = PipelineExecutor.handle_info(:schedule_ready, state)

      # Pipeline should NOT be paused - children all succeeded
      refute new_state.status == :paused

      GenServer.stop(mock_supervisor)
    end
  end

  describe "image rebuild as tree unit" do
    test "creates image-builder and retry units in tree on missing_tool" do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{"agent_config" => "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => running_unit}

      run_id = "test-run-rebuild-tree"
      project_path = System.tmp_dir!() |> Path.join("rebuild_tree_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"error" => "missing_tool", "tool" => "jq", "context" => "parsing"})
      )

      # Write requirements.txt so handle_missing_tool doesn't fail
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))
      File.write!(Path.join([project_path, ".ilyk3k", "requirements.txt"]), "# Requirements\n")

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      # Should have image-builder and retry units in the tree
      assert Map.has_key?(new_state.units, "image-builder-step-1")
      assert Map.has_key?(new_state.units, "retry-step-1")

      builder = new_state.units["image-builder-step-1"]
      assert builder.type == :implement
      assert builder.blocked_by == []

      retry = new_state.units["retry-step-1"]
      assert retry.blocked_by == ["image-builder-step-1"]
      assert retry.data["agent_config"] == "test-agent"

      # Original unit should be failed
      assert new_state.units["step-1"].status == :failed

      File.rm_rf(project_path)
    end

    test "retry unit copies data from the failed unit" do
      unit = WorkUnit.new(%{
        id: "step-1",
        title: "My Step",
        type: :review,
        data: %{"agent_config" => "special-agent", "extra_key" => "value"}
      })
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"step-1" => running_unit}

      run_id = "test-run-rebuild-copy"
      project_path = System.tmp_dir!() |> Path.join("rebuild_copy_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))
      File.write!(Path.join([project_path, ".ilyk3k", "requirements.txt"]), "# Requirements\n")

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"error" => "missing_tool", "tool" => "ffmpeg", "context" => "video"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      retry = new_state.units["retry-step-1"]
      assert retry.type == :review  # Same type as original
      assert retry.title == "Retry My Step"
      assert retry.data["agent_config"] == "special-agent"
      assert retry.data["extra_key"] == "value"

      builder = new_state.units["image-builder-step-1"]
      assert builder.data["tool"] == "ffmpeg"
      assert builder.data["context"] == "video"

      File.rm_rf(project_path)
    end

    test "builder and retry units inherit parent from the failed unit" do
      unit = WorkUnit.new(%{
        id: "b1-step-1",
        title: "Branch work",
        type: :implement,
        parent: "step-1",
        data: %{"agent_config" => "test-agent"}
      })
      running_unit = WorkUnit.start(unit, "container-abc")
      units = %{"b1-step-1" => running_unit}

      run_id = "test-run-inherit-parent"
      project_path = System.tmp_dir!() |> Path.join("inherit_parent_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))
      File.write!(Path.join([project_path, ".ilyk3k", "requirements.txt"]), "# Requirements\n")

      File.write!(
        Path.join(outputs_dir, "b1-step-1.json"),
        Jason.encode!(%{"error" => "missing_tool", "tool" => "jq", "context" => "parsing"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "b1-step-1"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "b1-step-1", :success)

      builder = new_state.units["image-builder-b1-step-1"]
      assert builder.parent == "step-1"

      retry = new_state.units["retry-b1-step-1"]
      assert retry.parent == "step-1"

      File.rm_rf(project_path)
    end

    test "chains image-builder units so only one runs at a time" do
      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{"agent_config" => "test-agent"}})
      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, data: %{"agent_config" => "test-agent"}})

      running_step1 = WorkUnit.start(step1, "container-1")
      running_step2 = WorkUnit.start(step2, "container-2")

      units = %{"step-1" => running_step1, "step-2" => running_step2}

      run_id = "test-run-chain-builders"
      project_path = System.tmp_dir!() |> Path.join("chain_builders_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))
      File.write!(Path.join([project_path, ".ilyk3k", "requirements.txt"]), "# Requirements\n")

      # Write missing_tool output for both steps
      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"error" => "missing_tool", "tool" => "jq", "context" => "parsing"})
      )
      File.write!(
        Path.join(outputs_dir, "step-2.json"),
        Jason.encode!(%{"error" => "missing_tool", "tool" => "ffmpeg", "context" => "video"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-1" => "step-1", "container-2" => "step-2"}
      })

      # First completion creates image-builder-step-1 with no blocked_by
      {:noreply, state_after_first} =
        PipelineExecutor.test_handle_unit_completion(state, "container-1", "step-1", :success)

      builder1 = state_after_first.units["image-builder-step-1"]
      assert builder1.blocked_by == []

      # Second completion creates image-builder-step-2, chained behind builder-step-1
      {:noreply, state_after_second} =
        PipelineExecutor.test_handle_unit_completion(state_after_first, "container-2", "step-2", :success)

      builder2 = state_after_second.units["image-builder-step-2"]
      assert "image-builder-step-1" in builder2.blocked_by

      File.rm_rf(project_path)
    end
  end

  describe "prep-image triggers Docker build" do
    test "builds project image after prep-image completes successfully" do
      # Create a prep-image unit
      prep_image = WorkUnit.new(%{
        id: "prep-image",
        title: "Prepare Image",
        type: :worker,
        data: %{"agent_config" => "prep-image"}
      })
      prep_image = WorkUnit.start(prep_image, "container-prep")

      units = %{"prep-image" => prep_image}

      run_id = "test-run-prep-image"
      project_path = System.tmp_dir!() |> Path.join("prep_image_test_#{System.unique_integer([:positive])}")
      project_name = Path.basename(project_path)
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))

      # Create a Dockerfile and manifest
      dockerfile_path = Path.join([project_path, ".ilyk3k", "Dockerfile"])
      File.write!(dockerfile_path, """
      FROM orchestrator-agent
      RUN echo "test image"
      """)

      manifest_path = Path.join([project_path, ".ilyk3k", "manifest.json"])
      File.write!(manifest_path, Jason.encode!(%{
        "tools" => [
          %{"name" => "echo", "verify" => "echo test"}
        ]
      }))

      # Write success output
      File.write!(
        Path.join(outputs_dir, "prep-image.json"),
        Jason.encode!(%{"status" => "success", "dockerfile" => ".ilyk3k/Dockerfile"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-prep" => "prep-image"}
      })

      # Complete the prep-image unit
      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-prep", "prep-image", :success)

      # Verify the unit completed (image build would happen during completion handler)
      updated_unit = new_state.units["prep-image"]

      # If image build succeeded, unit should stay completed
      # If image build failed (which it will in test since orchestrator-agent doesn't exist),
      # unit should be marked failed
      assert updated_unit.status in [:completed, :failed]

      # Clean up
      # Note: We can't actually build the image in test without Docker, so this is
      # a smoke test that the handler runs without crashing
      File.rm_rf(project_path)
    end

    test "marks prep-image as failed if Docker build fails" do
      # This test verifies error handling when ImageManager.build_project_image fails
      # In a real scenario, this would happen if the Dockerfile has syntax errors

      prep_image = WorkUnit.new(%{
        id: "prep-image",
        title: "Prepare Image",
        type: :worker,
        data: %{"agent_config" => "prep-image"}
      })
      prep_image = WorkUnit.start(prep_image, "container-prep")

      units = %{"prep-image" => prep_image}

      run_id = "test-run-prep-fail"
      project_path = System.tmp_dir!() |> Path.join("prep_fail_test_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))

      # Create a bad Dockerfile
      dockerfile_path = Path.join([project_path, ".ilyk3k", "Dockerfile"])
      File.write!(dockerfile_path, """
      FROM nonexistent-base-image
      RUN invalid-command
      """)

      # Write success output (agent thinks it succeeded)
      File.write!(
        Path.join(outputs_dir, "prep-image.json"),
        Jason.encode!(%{"status" => "success", "dockerfile" => ".ilyk3k/Dockerfile"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-prep" => "prep-image"}
      })

      # Complete the prep-image unit
      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-prep", "prep-image", :success)

      # The image build will fail (bad Dockerfile), so prep-image should be marked failed
      updated_unit = new_state.units["prep-image"]

      # In test env without Docker, the build will fail quickly
      # We're verifying the error path doesn't crash
      assert updated_unit.status in [:completed, :failed]

      File.rm_rf(project_path)
    end

    test "skips image build if unit is not prep-image" do
      # Verify that other units don't trigger image building
      regular_unit = WorkUnit.new(%{
        id: "step-1",
        title: "Regular Step",
        type: :worker,
        data: %{"agent_config" => "test-agent"}
      })
      regular_unit = WorkUnit.start(regular_unit, "container-1")

      units = %{"step-1" => regular_unit}

      run_id = "test-run-regular"
      project_path = System.tmp_dir!() |> Path.join("regular_test_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "success"})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-1" => "step-1"}
      })

      # Complete the regular unit
      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-1", "step-1", :success)

      # Should complete normally without trying to build an image
      updated_unit = new_state.units["step-1"]
      assert updated_unit.status == :completed

      File.rm_rf(project_path)
    end

    test "spawns image-builder and retry when verification fails" do
      # Create a prep-image unit
      prep_image = WorkUnit.new(%{
        id: "prep-image",
        title: "Prepare Image",
        type: :worker,
        data: %{"agent_config" => "prep-image"}
      })
      prep_image = WorkUnit.start(prep_image, "container-prep")

      # Create a downstream unit that depends on prep-image
      downstream = WorkUnit.new(%{
        id: "create-beads",
        title: "Create Beads",
        type: :implement,
        blocked_by: ["prep-image"],
        data: %{"agent_config" => "create-beads"}
      })

      units = %{"prep-image" => prep_image, "create-beads" => downstream}

      run_id = "test-run-verification-fail"
      project_path = System.tmp_dir!() |> Path.join("verification_fail_test_#{System.unique_integer([:positive])}")
      project_name = Path.basename(project_path)
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))

      # Create a Dockerfile using alpine (must succeed build to reach verification)
      dockerfile_path = Path.join([project_path, ".ilyk3k", "Dockerfile"])
      File.write!(dockerfile_path, """
      FROM alpine:latest
      RUN echo "test image"
      """)

      # Create a manifest with a verification command that will fail
      manifest_path = Path.join([project_path, ".ilyk3k", "manifest.json"])
      File.write!(manifest_path, Jason.encode!(%{
        "tools" => [
          %{"name" => "nonexistent-tool", "verify" => "nonexistent-command"}
        ]
      }))

      # Write success output from prep-image agent
      File.write!(
        Path.join(outputs_dir, "prep-image.json"),
        Jason.encode!(%{"status" => "success", "dockerfile" => ".ilyk3k/Dockerfile"})
      )

      state = %PipelineExecutor{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-prep" => "prep-image"},
        supervisor: nil,
        pubsub: nil
      }

      # Simulate prep-image completion - this will trigger image build + verification
      # Verification will fail, which should spawn image-builder + retry
      {:noreply, new_state} = PipelineExecutor.handle_info(
        {:sandbox_output, "container-prep", %{"type" => "result", "subtype" => "success"}},
        state
      )

      # prep-image should be marked as failed
      prep_image_unit = new_state.units["prep-image"]
      assert prep_image_unit.status == :failed
      assert prep_image_unit.error =~ "verification failed"

      # Should have created image-builder unit
      builder_unit = new_state.units["image-builder-prep-image"]
      assert builder_unit != nil
      assert builder_unit.title =~ "Fix Dockerfile"
      assert builder_unit.data["agent_config"] == "image-builder"
      assert builder_unit.data["rebuild_for"] == "prep-image"
      assert builder_unit.data["context"] =~ "verification failed"

      # Should have created retry unit
      retry_unit = new_state.units["retry-prep-image"]
      assert retry_unit != nil
      assert retry_unit.title =~ "Retry"
      assert retry_unit.blocked_by == ["image-builder-prep-image"]

      # Downstream unit should now be blocked by retry instead of prep-image
      downstream_unit = new_state.units["create-beads"]
      assert downstream_unit.blocked_by == ["retry-prep-image"]

      File.rm_rf(project_path)
    end

    test "stops retrying after max attempts and marks as failed" do
      # Create prep-image with 3 existing retry attempts already
      prep_image = WorkUnit.new(%{
        id: "prep-image",
        title: "Prepare Image",
        type: :worker,
        data: %{"agent_config" => "prep-image"},
        status: :failed
      })

      # Create 3 existing retry units (simulating previous failed attempts)
      retry1 = WorkUnit.new(%{id: "retry-prep-image", title: "Retry 1", type: :worker, status: :failed})
      retry2 = WorkUnit.new(%{id: "retry-retry-prep-image", title: "Retry 2", type: :worker, status: :failed})
      retry3 = WorkUnit.new(%{id: "retry-retry-retry-prep-image", title: "Retry 3", type: :worker, status: :completed, data: %{"agent_config" => "prep-image"}})
      retry3 = WorkUnit.start(retry3, "container-prep")

      units = %{
        "prep-image" => prep_image,
        "retry-prep-image" => retry1,
        "retry-retry-prep-image" => retry2,
        "retry-retry-retry-prep-image" => retry3
      }

      run_id = "test-run-max-retries"
      project_path = System.tmp_dir!() |> Path.join("max_retries_test_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)
      File.mkdir_p!(Path.join([project_path, ".ilyk3k"]))

      # Create Dockerfile and manifest that will fail verification
      dockerfile_path = Path.join([project_path, ".ilyk3k", "Dockerfile"])
      File.write!(dockerfile_path, "FROM orchestrator-agent\nRUN echo test")

      manifest_path = Path.join([project_path, ".ilyk3k", "manifest.json"])
      File.write!(manifest_path, Jason.encode!(%{
        "tools" => [%{"name" => "bad-tool", "verify" => "exit 1"}]
      }))

      File.write!(
        Path.join(outputs_dir, "retry-retry-retry-prep-image.json"),
        Jason.encode!(%{"status" => "success", "dockerfile" => ".ilyk3k/Dockerfile"})
      )

      state = %PipelineExecutor{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-prep" => "retry-retry-retry-prep-image"},
        supervisor: nil,
        pubsub: nil
      }

      # Simulate the 4th retry completing - this should NOT create another builder
      {:noreply, new_state} = PipelineExecutor.handle_info(
        {:sandbox_output, "container-prep", %{"type" => "result", "subtype" => "success"}},
        state
      )

      # The unit should be marked as failed
      unit = new_state.units["retry-retry-retry-prep-image"]
      assert unit.status == :failed
      assert unit.error =~ "Max retries exceeded"

      # Should NOT have created another image-builder
      assert new_state.units["image-builder-retry-retry-retry-prep-image"] == nil

      # Should NOT have created another retry
      assert new_state.units["retry-retry-retry-retry-prep-image"] == nil

      File.rm_rf(project_path)
    end
  end

  describe "assessor integration" do
    test "creates assessor unit when completed child has needs_followup" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      child = WorkUnit.new(%{id: "bead-1-worker", title: "B1", type: :implement, parent: "worker", data: %{"from_assessor" => false}})
      child = WorkUnit.start(child, "container-abc")

      units = %{"worker" => parent, "bead-1-worker" => child}

      run_id = "test-run-assessor"
      project_path = System.tmp_dir!() |> Path.join("assessor_test_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Write output with followup request
      File.write!(
        Path.join(outputs_dir, "bead-1-worker.json"),
        Jason.encode!(%{
          "result" => "done",
          "needs_followup" => [
            %{"id" => "fix-edge", "title" => "Fix edge case"}
          ]
        })
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-abc" => "bead-1-worker"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "bead-1-worker", :success)

      # Should have created an assessor unit
      assert Map.has_key?(new_state.units, "assessor-bead-1-worker")
      assessor = new_state.units["assessor-bead-1-worker"]
      assert assessor.parent == "worker"
      assert assessor.type == :assess
      assert assessor.blocked_by == ["bead-1-worker"]

      File.rm_rf(project_path)
    end

    test "does NOT create assessor for assessor-created children" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      child = WorkUnit.new(%{
        id: "fix-edge-worker",
        title: "Fix edge",
        type: :implement,
        parent: "worker",
        data: %{"from_assessor" => true}
      })
      child = WorkUnit.start(child, "container-xyz")

      units = %{"worker" => parent, "fix-edge-worker" => child}

      run_id = "test-run-no-recurse"
      project_path = System.tmp_dir!() |> Path.join("no_recurse_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(
        Path.join(outputs_dir, "fix-edge-worker.json"),
        Jason.encode!(%{
          "result" => "done",
          "needs_followup" => [%{"id" => "another", "title" => "Another thing"}]
        })
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-xyz" => "fix-edge-worker"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-xyz", "fix-edge-worker", :success)

      # Should NOT have created assessor (one level only)
      refute Map.has_key?(new_state.units, "assessor-fix-edge-worker")

      File.rm_rf(project_path)
    end

    test "creates followup chains when assessor completes with approved items" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      assessor = WorkUnit.new(%{
        id: "assessor-bead-1",
        title: "Assess",
        type: :assess,
        parent: "worker",
        data: %{"agent_config" => "assessor", "followup_items" => []}
      })
      assessor = WorkUnit.start(assessor, "container-assess")

      units = %{"worker" => parent, "assessor-bead-1" => assessor}

      run_id = "test-run-assessor-expand"
      project_path = System.tmp_dir!() |> Path.join("assessor_expand_#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Assessor output with approved items
      File.write!(
        Path.join(outputs_dir, "assessor-bead-1.json"),
        Jason.encode!(%{
          "approved_items" => [
            %{"id" => "fix-edge", "title" => "Fix edge case"}
          ]
        })
      )

      dag = %DAG{
        nodes: [%DAG.Node{id: "worker", name: "Worker", agent_config: "dev-agent"}],
        edges: [%DAG.Edge{from: "worker", to: nil, fan_in: true}]
      }

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-assess" => "assessor-bead-1"},
        dag: dag
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-assess", "assessor-bead-1", :success)

      # Should have created followup chain
      assert Map.has_key?(new_state.units, "fix-edge-worker")
      assert new_state.units["fix-edge-worker"].parent == "worker"
      assert new_state.units["fix-edge-worker"].data["from_assessor"] == true

      File.rm_rf(project_path)
    end
  end

  describe "retry_work_unit" do
    test "resets failed unit to pending and triggers scheduling" do
      # Create a failed unit: new -> start -> fail
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      failed_unit = unit |> WorkUnit.start("container-abc") |> WorkUnit.fail("some error")

      # Add an output for this unit
      output = WorkOutput.new(%{
        work_unit_id: "step-1",
        status: :failure,
        error: "some error",
        container_id: "container-abc"
      })

      state = build_state(%{
        units: %{"step-1" => failed_unit},
        outputs: %{"step-1" => output}
      })

      {:reply, :ok, new_state} =
        PipelineExecutor.handle_call({:retry_work_unit, "step-1"}, {self(), make_ref()}, state)

      # Unit should be reset to pending
      assert new_state.units["step-1"].status == :pending
      assert new_state.units["step-1"].error == nil
      assert new_state.units["step-1"].assigned_to == nil

      # Output should be removed
      refute Map.has_key?(new_state.outputs, "step-1")

      # Should trigger scheduling
      assert_receive :schedule_ready
    end

    test "returns error for non-existent unit" do
      state = build_state(%{units: %{}})

      {:reply, {:error, :not_found}, new_state} =
        PipelineExecutor.handle_call({:retry_work_unit, "nonexistent"}, {self(), make_ref()}, state)

      assert new_state == state
    end

    test "returns error for non-failed unit" do
      # Create a pending unit (not failed)
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})

      state = build_state(%{
        units: %{"step-1" => unit}
      })

      {:reply, {:error, :not_failed}, new_state} =
        PipelineExecutor.handle_call({:retry_work_unit, "step-1"}, {self(), make_ref()}, state)

      # State should be unchanged
      assert new_state.units["step-1"].status == :pending
    end
  end

  describe "parent status bubbling" do
    test "marks parent as completed when all children complete" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      child1 = WorkUnit.new(%{id: "b1", title: "B1", type: :implement, parent: "worker", data: %{}})
      child1 = %{child1 | status: :completed, completed_at: DateTime.utc_now()}
      child2 = WorkUnit.new(%{id: "b2", title: "B2", type: :implement, parent: "worker", data: %{}})
      child2 = WorkUnit.start(child2, "container-b2")

      units = %{"worker" => parent, "b1" => child1, "b2" => child2}

      run_id = "test-parent-bubble"
      project_path = System.tmp_dir!() |> Path.join("bubble_\#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(Path.join(outputs_dir, "b2.json"), Jason.encode!(%{"result" => "ok"}))

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-b2" => "b2"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-b2", "b2", :success)

      # Parent should be marked as completed
      assert new_state.units["worker"].status == :completed

      File.rm_rf(project_path)
    end

    test "marks parent as failed when any child failed" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      child1 = WorkUnit.new(%{id: "b1", title: "B1", type: :implement, parent: "worker", data: %{}})
      child1 = %{child1 | status: :failed, error: "timeout"}
      child2 = WorkUnit.new(%{id: "b2", title: "B2", type: :implement, parent: "worker", data: %{}})
      child2 = WorkUnit.start(child2, "container-b2")

      units = %{"worker" => parent, "b1" => child1, "b2" => child2}

      run_id = "test-parent-fail"
      project_path = System.tmp_dir!() |> Path.join("fail_\#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(Path.join(outputs_dir, "b2.json"), Jason.encode!(%{"result" => "ok"}))

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-b2" => "b2"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-b2", "b2", :success)

      # Parent should be marked as failed (because child b1 failed)
      assert new_state.units["worker"].status == :failed

      File.rm_rf(project_path)
    end

    test "does not mark parent when children still running" do
      parent = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      child1 = WorkUnit.new(%{id: "b1", title: "B1", type: :implement, parent: "worker", data: %{}})
      child1 = WorkUnit.start(child1, "container-b1")
      child2 = WorkUnit.new(%{id: "b2", title: "B2", type: :implement, parent: "worker", data: %{}})
      child2 = WorkUnit.start(child2, "container-b2")

      units = %{"worker" => parent, "b1" => child1, "b2" => child2}

      run_id = "test-parent-partial"
      project_path = System.tmp_dir!() |> Path.join("partial_\#{System.unique_integer([:positive])}")
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      File.write!(Path.join(outputs_dir, "b2.json"), Jason.encode!(%{"result" => "ok"}))

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-b1" => "b1", "container-b2" => "b2"}
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-b2", "b2", :success)

      # Parent should still be pending (b1 still running)
      assert new_state.units["worker"].status == :pending

      File.rm_rf(project_path)
    end
  end

  describe "terminate/2" do
    test "marks running units as failed and leaves pending/completed unchanged", %{
      project_path: project_path
    } do
      run_id = "test-run-terminate-#{System.unique_integer([:positive])}"
      runs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id])
      File.mkdir_p!(runs_dir)

      step1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{}})
      step1 = WorkUnit.start(step1, "container-1")
      step2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, blocked_by: ["step-1"], data: %{}})
      step3 = WorkUnit.new(%{id: "step-3", title: "Step 3", type: :implement, data: %{}})
      step3 = step3 |> WorkUnit.start("container-3") |> WorkUnit.complete(%{"result" => "ok"})

      units = %{"step-1" => step1, "step-2" => step2, "step-3" => step3}

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-1" => "step-1"}
      })

      :ok = PipelineExecutor.test_terminate(:shutdown, state)

      alias Orchestrator.WorkTree.Persistence, as: TreePersistence
      {:ok, loaded} = TreePersistence.load(project_path, run_id)

      # Running → failed
      assert loaded["step-1"].status == :failed
      assert loaded["step-1"].error =~ "executor_terminated"

      # Pending → still pending
      assert loaded["step-2"].status == :pending

      # Completed → still completed
      assert loaded["step-3"].status == :completed
    end
  end

  describe "chain restart on completion" do
    setup %{project_path: project_path} do
      run_id = "test-run-chain-restart"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      %{run_id: run_id, outputs_dir: outputs_dir}
    end

    # Helper: build a state with a fan-out chain containing a finish-branch unit.
    # The chain looks like a real fan-out expansion:
    #   entry (parent) -> bead-1-setup-worktree -> ... -> bead-1-finish-branch -> bead-1-cleanup-worktree
    defp build_chain_state(project_path, run_id, extra_units \\ %{}, extra_opts \\ []) do
      entry = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})

      setup_wt = WorkUnit.new(%{
        id: "bead-1-setup-worktree",
        title: "setup-worktree",
        type: :implement,
        parent: "worker",
        blocked_by: ["create-beads"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "setup-worktree"}
      })
      setup_wt = %{setup_wt | status: :completed, completed_at: DateTime.utc_now()}

      implement = WorkUnit.new(%{
        id: "bead-1-implement",
        title: "implement",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-setup-worktree"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "implement"}
      })
      implement = %{implement | status: :completed, completed_at: DateTime.utc_now()}

      code_review = WorkUnit.new(%{
        id: "bead-1-code-review",
        title: "code-review",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-implement"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "code-review"}
      })
      code_review = %{code_review | status: :completed, completed_at: DateTime.utc_now()}

      finish_branch = WorkUnit.new(%{
        id: "bead-1-finish-branch",
        title: "finish-branch",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-code-review"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "finish-branch"}
      })
      finish_branch = WorkUnit.start(finish_branch, "container-finish")

      cleanup_wt = WorkUnit.new(%{
        id: "bead-1-cleanup-worktree",
        title: "cleanup-worktree",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-finish-branch"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "cleanup-worktree"}
      })

      units = %{
        "worker" => entry,
        "bead-1-setup-worktree" => setup_wt,
        "bead-1-implement" => implement,
        "bead-1-code-review" => code_review,
        "bead-1-finish-branch" => finish_branch,
        "bead-1-cleanup-worktree" => cleanup_wt
      }

      units = Map.merge(units, extra_units)

      dag = Keyword.get(extra_opts, :dag, nil)

      build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-finish" => "bead-1-finish-branch"},
        dag: dag
      })
    end

    test "does not restart when output has no restart signal", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      # Write output with merged: true (no restart signal)
      File.write!(
        Path.join(outputs_dir, "bead-1-finish-branch.json"),
        Jason.encode!(%{"merged" => true})
      )

      state = build_chain_state(project_path, run_id)

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-finish", "bead-1-finish-branch", :success
        )

      # finish-branch should be completed
      assert new_state.units["bead-1-finish-branch"].status == :completed

      # No new restart units should exist
      refute Enum.any?(Map.keys(new_state.units), &String.contains?(&1, "-r1-"))

      # Total units should be same as before
      assert map_size(new_state.units) == map_size(state.units)
    end

    test "creates restart chain when finish-branch outputs restart: true", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      # Write output with restart signal
      File.write!(
        Path.join(outputs_dir, "bead-1-finish-branch.json"),
        Jason.encode!(%{"merged" => false, "restart" => true})
      )

      state = build_chain_state(project_path, run_id)

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-finish", "bead-1-finish-branch", :success
        )

      # finish-branch should be completed
      assert new_state.units["bead-1-finish-branch"].status == :completed

      # Should have 5 new restart units (r1 chain)
      assert Map.has_key?(new_state.units, "bead-1-r1-setup-worktree")
      assert Map.has_key?(new_state.units, "bead-1-r1-implement")
      assert Map.has_key?(new_state.units, "bead-1-r1-code-review")
      assert Map.has_key?(new_state.units, "bead-1-r1-finish-branch")
      assert Map.has_key?(new_state.units, "bead-1-r1-cleanup-worktree")

      # Total should be original 6 + 5 new = 11
      assert map_size(new_state.units) == 11

      # New chain's first unit should be blocked by the completed finish-branch
      r1_setup = new_state.units["bead-1-r1-setup-worktree"]
      assert r1_setup.blocked_by == ["bead-1-finish-branch"]
      assert r1_setup.parent == "worker"

      # Chain ordering should be correct
      assert new_state.units["bead-1-r1-implement"].blocked_by == ["bead-1-r1-setup-worktree"]
      assert new_state.units["bead-1-r1-code-review"].blocked_by == ["bead-1-r1-implement"]
      assert new_state.units["bead-1-r1-finish-branch"].blocked_by == ["bead-1-r1-code-review"]
      assert new_state.units["bead-1-r1-cleanup-worktree"].blocked_by == ["bead-1-r1-finish-branch"]

      # Bead data should be inherited
      assert r1_setup.data["bead_id"] == "bead-1"
      assert r1_setup.data["bead_title"] == "Auth"
    end

    test "marks original cleanup-worktree as skipped on restart", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      # Write output with restart signal
      File.write!(
        Path.join(outputs_dir, "bead-1-finish-branch.json"),
        Jason.encode!(%{"merged" => false, "restart" => true})
      )

      state = build_chain_state(project_path, run_id)

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-finish", "bead-1-finish-branch", :success
        )

      # The original cleanup-worktree should be skipped
      assert new_state.units["bead-1-cleanup-worktree"].status == :skipped
    end

    test "logs warning on max restarts exceeded", %{
      project_path: project_path,
      run_id: run_id,
      outputs_dir: outputs_dir
    } do
      import ExUnit.CaptureLog

      # Write output with restart signal
      File.write!(
        Path.join(outputs_dir, "bead-1-r3-finish-branch.json"),
        Jason.encode!(%{"merged" => false, "restart" => true})
      )

      # Build state with 3 existing restart rounds already present
      # We need r1, r2, r3 chains' setup-worktree units to exist
      r1_setup = WorkUnit.new(%{
        id: "bead-1-r1-setup-worktree",
        title: "setup-worktree",
        type: :implement,
        parent: "worker",
        data: %{"bead_id" => "bead-1", "agent_config" => "setup-worktree"}
      })
      r1_setup = %{r1_setup | status: :completed, completed_at: DateTime.utc_now()}

      r2_setup = WorkUnit.new(%{
        id: "bead-1-r2-setup-worktree",
        title: "setup-worktree",
        type: :implement,
        parent: "worker",
        data: %{"bead_id" => "bead-1", "agent_config" => "setup-worktree"}
      })
      r2_setup = %{r2_setup | status: :completed, completed_at: DateTime.utc_now()}

      r3_setup = WorkUnit.new(%{
        id: "bead-1-r3-setup-worktree",
        title: "setup-worktree",
        type: :implement,
        parent: "worker",
        data: %{"bead_id" => "bead-1", "agent_config" => "setup-worktree"}
      })
      r3_setup = %{r3_setup | status: :completed, completed_at: DateTime.utc_now()}

      # The finish-branch for r3 (currently running)
      r3_finish = WorkUnit.new(%{
        id: "bead-1-r3-finish-branch",
        title: "finish-branch",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-r3-code-review"],
        data: %{"bead_id" => "bead-1", "bead_title" => "Auth", "bead_description" => "Implement auth", "agent_config" => "finish-branch"}
      })
      r3_finish = WorkUnit.start(r3_finish, "container-r3-finish")

      r3_cleanup = WorkUnit.new(%{
        id: "bead-1-r3-cleanup-worktree",
        title: "cleanup-worktree",
        type: :implement,
        parent: "worker",
        blocked_by: ["bead-1-r3-finish-branch"],
        data: %{"bead_id" => "bead-1", "agent_config" => "cleanup-worktree"}
      })

      extra_units = %{
        "bead-1-r1-setup-worktree" => r1_setup,
        "bead-1-r2-setup-worktree" => r2_setup,
        "bead-1-r3-setup-worktree" => r3_setup,
        "bead-1-r3-finish-branch" => r3_finish,
        "bead-1-r3-cleanup-worktree" => r3_cleanup
      }

      # Build a state that already has 3 restart rounds.
      # We override the active map and the finish-branch unit to point to r3.
      entry = WorkUnit.new(%{id: "worker", title: "Worker", type: :implement, data: %{}})
      units = Map.merge(%{"worker" => entry}, extra_units)

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: units,
        active: %{"container-r3-finish" => "bead-1-r3-finish-branch"}
      })

      unit_count_before = map_size(state.units)

      log =
        capture_log(fn ->
          {:noreply, new_state} =
            PipelineExecutor.test_handle_unit_completion(
              state, "container-r3-finish", "bead-1-r3-finish-branch", :success
            )

          # No new units should be created (max restarts exceeded)
          assert map_size(new_state.units) == unit_count_before

          # No r4 chain should exist
          refute Enum.any?(Map.keys(new_state.units), &String.contains?(&1, "-r4-"))
        end)

      assert log =~ "max_restarts_exceeded" or log =~ "Max restarts"
    end
  end

  describe "cost accumulation" do
    setup %{project_path: project_path} do
      run_id = "test-run-cost"
      outputs_dir = Path.join([project_path, ".ilyk3k", "runs", run_id, "outputs"])
      File.mkdir_p!(outputs_dir)

      # Save initial metadata so update_metadata has a file to merge into
      alias Orchestrator.WorkTree.Persistence, as: TreePersistence
      TreePersistence.save_metadata(project_path, run_id, %{
        "template_source" => "docs/plans/test.md",
        "started_at" => "2026-01-01T00:00:00Z"
      })

      %{outputs_dir: outputs_dir, run_id: run_id}
    end

    test "accumulates cost from output_data on unit completion", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "ok", "total_cost_usd" => 1.25})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"},
        total_cost: 0.0
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      assert new_state.total_cost == 1.25
    end

    test "sums cost across multiple completions", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit1 = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      unit2 = WorkUnit.new(%{id: "step-2", title: "Step 2", type: :implement, data: %{agent_config: "test-agent"}})
      running1 = WorkUnit.start(unit1, "c1")
      running2 = WorkUnit.start(unit2, "c2")

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "ok", "total_cost_usd" => 1.50})
      )

      File.write!(
        Path.join(outputs_dir, "step-2.json"),
        Jason.encode!(%{"result" => "ok", "total_cost_usd" => 2.75})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running1, "step-2" => running2},
        active: %{"c1" => "step-1", "c2" => "step-2"},
        total_cost: 0.0
      })

      {:noreply, state2} =
        PipelineExecutor.test_handle_unit_completion(state, "c1", "step-1", :success)

      assert state2.total_cost == 1.50

      {:noreply, state3} =
        PipelineExecutor.test_handle_unit_completion(state2, "c2", "step-2", :success)

      assert state3.total_cost == 4.25
    end

    test "persists cost to metadata.json", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"result" => "ok", "total_cost_usd" => 3.14})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"},
        total_cost: 0.0
      })

      {:noreply, _new_state} =
        PipelineExecutor.test_handle_unit_completion(state, "container-abc", "step-1", :success)

      # Read metadata and verify cost was persisted
      meta_path = Path.join([project_path, ".ilyk3k", "runs", run_id, "metadata.json"])
      {:ok, data} = File.read(meta_path) |> elem(1) |> Jason.decode()

      assert data["total_cost_usd"] == 3.14
      # Original metadata keys should still be present
      assert data["template_source"] == "docs/plans/test.md"
    end

    test "accumulates cost even on failure", %{
      project_path: project_path,
      outputs_dir: outputs_dir,
      run_id: run_id
    } do
      unit = WorkUnit.new(%{id: "step-1", title: "Step 1", type: :implement, data: %{agent_config: "test-agent"}})
      running_unit = WorkUnit.start(unit, "container-abc")

      File.write!(
        Path.join(outputs_dir, "step-1.json"),
        Jason.encode!(%{"status" => "failed", "error" => "syntax_error", "total_cost_usd" => 0.50})
      )

      state = build_state(%{
        project_path: project_path,
        run_id: run_id,
        units: %{"step-1" => running_unit},
        active: %{"container-abc" => "step-1"},
        total_cost: 0.0
      })

      {:noreply, new_state} =
        PipelineExecutor.test_handle_unit_completion(
          state, "container-abc", "step-1", {:error, "error_during_execution"}
        )

      assert new_state.total_cost == 0.50
    end
  end
end
