# apps/orchestrator_web/test/orchestrator_web/seeder_test.exs
defmodule OrchestratorWeb.SeederTest do
  use ExUnit.Case, async: true

  alias OrchestratorWeb.Seeder

  setup do
    test_dir = Path.join(System.tmp_dir!(), "seeder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(test_dir)

    # Enable seeding for this test (disabled by default in test env)
    Application.put_env(:orchestrator_web, :skip_seeding, false)

    on_exit(fn ->
      File.rm_rf(test_dir)
      Application.put_env(:orchestrator_web, :skip_seeding, true)
    end)

    %{project_path: test_dir}
  end

  describe "seed/1" do
    test "creates requirements.txt with header comment", %{project_path: project_path} do
      Seeder.seed(project_path)

      req_path = Path.join([project_path, ".i-love-you-3000", "requirements.txt"])
      assert File.exists?(req_path)

      content = File.read!(req_path)
      assert String.contains?(content, "# Project Requirements")
      assert String.contains?(content, "# Add tools and runtimes needed")
    end

    test "does not overwrite existing requirements.txt", %{project_path: project_path} do
      orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
      File.mkdir_p!(orchestrator_dir)

      req_path = Path.join(orchestrator_dir, "requirements.txt")
      File.write!(req_path, "# Custom requirements\nemacs\n")

      Seeder.seed(project_path)

      content = File.read!(req_path)
      assert content == "# Custom requirements\nemacs\n"
    end
  end

  describe "seed agents" do
    test "seed agents include skill-driven pipeline agents" do
      agents_path = Application.app_dir(:orchestrator_web, "priv/seed_agents")
      files = File.ls!(agents_path) |> Enum.sort()

      assert "setup-worktree.json" in files
      assert "implement.json" in files
      assert "finish-branch.json" in files
      assert "cleanup-worktree.json" in files
      refute "worker.json" in files
      refute "finish-dev.json" in files

      # Verify code-review has TDD skill
      {:ok, cr} = File.read(Path.join(agents_path, "code-review.json"))
      {:ok, cr_data} = Jason.decode(cr)
      assert "test-driven-development" in cr_data["skills"]
      assert "requesting-code-review" in cr_data["skills"]
    end
  end

  describe "seed skills" do
    test "seed skills include fan-out agent skills" do
      skills_path = Application.app_dir(:orchestrator_web, "priv/seed_skills")
      dirs = File.ls!(skills_path) |> Enum.sort()

      for skill <- ["using-git-worktrees", "test-driven-development",
                    "requesting-code-review", "finishing-a-development-branch"] do
        assert skill in dirs, "Missing seed skill: #{skill}"
        skill_md = Path.join([skills_path, skill, "SKILL.md"])
        assert File.exists?(skill_md), "Missing SKILL.md for #{skill}"
      end
    end
  end

  describe "seed DAG structure" do
    test "seed DAG has 5-node fan-out chain" do
      dag_path = Application.app_dir(:orchestrator_web, "priv/seed_dag.json")
      {:ok, content} = File.read(dag_path)
      {:ok, dag_data} = Jason.decode(content)

      node_ids = Enum.map(dag_data["nodes"], & &1["id"])
      assert "setup-worktree" in node_ids
      assert "implement" in node_ids
      assert "code-review" in node_ids
      assert "finish-branch" in node_ids
      assert "cleanup-worktree" in node_ids
      assert "pipeline-complete" in node_ids
      refute "worker" in node_ids
      refute "finish-dev" in node_ids

      # Verify fan-out/fan-in edges
      edges = dag_data["edges"]
      fan_out_edge = Enum.find(edges, & &1["fan_out"])
      assert fan_out_edge["from"] == "create-beads"
      assert fan_out_edge["to"] == "setup-worktree"

      fan_in_edge = Enum.find(edges, & &1["fan_in"])
      assert fan_in_edge["from"] == "cleanup-worktree"
      assert fan_in_edge["to"] == "pipeline-complete"
    end
  end
end
