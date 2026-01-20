defmodule OrchestratorWeb.Seeder do
  @moduledoc """
  Seeds a project with default DAG, skills, and agent configs.
  """

  @seed_skills_dir "priv/seed_skills"
  @seed_agents_dir "priv/seed_agents"
  @seed_dag "priv/seed_dag.json"

  def seed(project_path) do
    # Skip seeding in test environment
    if Application.get_env(:orchestrator_web, :skip_seeding, false) do
      :ok
    else
      do_seed(project_path)
    end
  end

  defp do_seed(project_path) do
    orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
    skills_dir = Path.join(orchestrator_dir, "skills")
    agents_dir = Path.join(orchestrator_dir, "agents")

    File.mkdir_p!(skills_dir)
    File.mkdir_p!(agents_dir)

    # Copy seed skills
    seed_skills_path = Application.app_dir(:orchestrator_web, @seed_skills_dir)
    copy_seed_files(seed_skills_path, skills_dir)

    # Copy seed agent configs
    seed_agents_path = Application.app_dir(:orchestrator_web, @seed_agents_dir)
    copy_seed_files(seed_agents_path, agents_dir)

    # Copy seed DAG if none exists
    dag_path = Path.join(orchestrator_dir, "dag.json")

    unless File.exists?(dag_path) do
      seed_dag_path = Application.app_dir(:orchestrator_web, @seed_dag)

      if File.exists?(seed_dag_path) do
        File.cp!(seed_dag_path, dag_path)
      end
    end

    # Create requirements.txt if none exists
    req_path = Path.join(orchestrator_dir, "requirements.txt")

    unless File.exists?(req_path) do
      File.write!(req_path, """
      # Project Requirements
      #
      # Add tools and runtimes needed by your project here.
      # The image builder agent reads this file when creating the Docker image.
      #
      # Format: one tool per line, optional comment with reason
      # Example:
      #   python3 (for validation hooks)
      #   emacs (for elisp syntax checking)
      #
      """)
    end

    :ok
  end

  defp copy_seed_files(src_dir, dst_dir) do
    if File.dir?(src_dir) do
      File.ls!(src_dir)
      |> Enum.each(fn file ->
        src = Path.join(src_dir, file)
        dst = Path.join(dst_dir, file)

        unless File.exists?(dst) do
          if File.dir?(src) do
            # Copy directories recursively (for skills)
            File.cp_r!(src, dst)
          else
            # Copy files (for agent configs)
            File.cp!(src, dst)
          end
        end
      end)
    end
  end

  def seeded?(project_path) do
    dag_path = Path.join([project_path, ".i-love-you-3000", "dag.json"])
    File.exists?(dag_path)
  end
end
