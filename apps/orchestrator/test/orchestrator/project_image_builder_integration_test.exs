defmodule Orchestrator.ProjectImageBuilderIntegrationTest do
  @moduledoc """
  Integration test for project image building.
  Tests the full build loop with real Docker.

  Run with: mix test apps/orchestrator/test/orchestrator/project_image_builder_integration_test.exs --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Orchestrator.Sandbox.ImageManager

  setup_all do
    case System.cmd("docker", ["info"], stderr_to_stdout: true) do
      {_, 0} -> :ok
      _ -> raise "Docker is not available. Start Docker Desktop to run integration tests."
    end
  end

  setup do
    test_dir =
      Path.join(System.tmp_dir!(), "integration_test_#{System.unique_integer([:positive])}")

    project_name = "integration-test-#{System.unique_integer([:positive])}"

    File.mkdir_p!(Path.join(test_dir, ".ilyk3k"))
    File.mkdir_p!(Path.join(test_dir, "docs/plans"))

    # Write a simple plan
    plan_content = """
    # Test Plan

    ## Required Tools
    - curl
    - jq
    """

    File.write!(Path.join(test_dir, "docs/plans/test-plan.md"), plan_content)

    # For this integration test, we pre-create a simple Dockerfile
    # since we're testing the build loop, not the agent writing the Dockerfile
    dockerfile_content = """
    FROM orchestrator-agent
    RUN echo "test project image for #{project_name}"
    """

    File.write!(Path.join(test_dir, ".ilyk3k/Dockerfile"), dockerfile_content)

    on_exit(fn ->
      File.rm_rf(test_dir)
      # Cleanup image
      System.cmd("docker", ["rmi", "-f", ImageManager.project_image_name(project_name)],
        stderr_to_stdout: true
      )
    end)

    %{
      project_path: test_dir,
      project_name: project_name
    }
  end

  test "builds project image from pre-existing Dockerfile", %{
    project_path: project_path,
    project_name: project_name
  } do
    # Directly test the image building, bypassing agent spawn
    result = ImageManager.build_project_image(project_path, project_name)

    assert result == :ok
    assert ImageManager.project_image_exists?(project_name)
  end

  test "image_for_project returns project image after build", %{
    project_path: project_path,
    project_name: project_name
  } do
    # Build the image first
    :ok = ImageManager.build_project_image(project_path, project_name)

    # Now image_for_project should return the project image, not default
    selected_image = ImageManager.image_for_project(project_name)
    assert selected_image == ImageManager.project_image_name(project_name)
    assert selected_image != ImageManager.default_image()
  end
end
