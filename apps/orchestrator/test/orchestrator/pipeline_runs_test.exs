defmodule Orchestrator.PipelineRunsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.PipelineRuns

  @test_project System.tmp_dir!() |> Path.join("pipeline_runs_test_#{:rand.uniform(10000)}")

  setup do
    File.mkdir_p!(Path.join(@test_project, ".i-love-you-3000"))
    on_exit(fn -> File.rm_rf!(@test_project) end)
    %{project_path: @test_project}
  end

  describe "create/3" do
    test "creates a new pipeline run", %{project_path: project_path} do
      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test-design.md", max_workers: 3)

      assert run.id =~ ~r/^run-/
      assert run.design_doc == "docs/plans/test-design.md"
      assert run.status == :running
      assert run.current_node == nil
      assert run.completed_nodes == []
      assert run.max_workers == 3
    end
  end

  describe "get/2" do
    test "retrieves a pipeline run by id", %{project_path: project_path} do
      {:ok, created} = PipelineRuns.create(project_path, "docs/plans/test.md", [])
      {:ok, retrieved} = PipelineRuns.get(project_path, created.id)

      assert retrieved.id == created.id
      assert retrieved.design_doc == "docs/plans/test.md"
    end

    test "returns error for missing run", %{project_path: project_path} do
      assert {:error, :not_found} = PipelineRuns.get(project_path, "run-nonexistent")
    end
  end

  describe "update/3" do
    test "updates pipeline run fields", %{project_path: project_path} do
      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test.md", [])

      {:ok, updated} =
        PipelineRuns.update(project_path, run.id, %{
          current_node: "write-plan",
          completed_nodes: ["brainstorming"]
        })

      assert updated.current_node == "write-plan"
      assert updated.completed_nodes == ["brainstorming"]
    end
  end

  describe "status :rebuilding" do
    setup do
      test_dir = Path.join(System.tmp_dir!(), "runs_rebuild_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))
      File.mkdir_p!(Path.join(test_dir, "docs/plans"))
      File.write!(Path.join(test_dir, "docs/plans/test-design.md"), "# Test")

      on_exit(fn -> File.rm_rf!(test_dir) end)
      %{project_path: test_dir}
    end

    test "supports :rebuilding status", %{project_path: project_path} do
      {:ok, run} = PipelineRuns.create(project_path, "docs/plans/test-design.md", [])

      {:ok, updated} = PipelineRuns.update(project_path, run.id, %{status: :rebuilding})

      assert updated.status == :rebuilding

      # Verify it persists
      {:ok, reloaded} = PipelineRuns.get(project_path, run.id)
      assert reloaded.status == :rebuilding
    end
  end

  describe "list_available_designs/1" do
    test "returns design docs not yet run", %{project_path: project_path} do
      # Create docs/plans with design files
      plans_dir = Path.join(project_path, "docs/plans")
      File.mkdir_p!(plans_dir)
      File.write!(Path.join(plans_dir, "2026-01-19-feature-a-design.md"), "# Feature A")
      File.write!(Path.join(plans_dir, "2026-01-19-feature-b-design.md"), "# Feature B")
      File.write!(Path.join(plans_dir, "2026-01-19-feature-c-implementation.md"), "# Impl")

      # Run one of them
      PipelineRuns.create(project_path, "docs/plans/2026-01-19-feature-a-design.md", [])

      available = PipelineRuns.list_available_designs(project_path)

      assert length(available) == 1
      assert "docs/plans/2026-01-19-feature-b-design.md" in available
    end
  end
end
