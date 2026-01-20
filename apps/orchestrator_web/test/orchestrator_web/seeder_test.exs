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
      File.rm_rf!(test_dir)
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
end
