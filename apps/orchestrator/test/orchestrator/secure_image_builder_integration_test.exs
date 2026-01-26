defmodule Orchestrator.SecureImageBuilderIntegrationTest do
  @moduledoc """
  Integration tests for the secure image builder flow.
  Requires Docker to be running.
  """
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag :docker

  alias Orchestrator.ProjectImageBuilder
  alias Orchestrator.Sandbox.ImageManager

  setup do
    test_dir = Path.join(System.tmp_dir!(), "secure_builder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir}
  end

  describe "secure image builder flow" do
    @tag :docker
    test "agent writes files, orchestrator builds and verifies", %{project_path: project_path} do
      # Create a simple Dockerfile that the agent "wrote"
      dockerfile = """
      FROM alpine:latest
      RUN apk add --no-cache bash
      """

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "Dockerfile"]),
        dockerfile
      )

      # Create a manifest
      manifest = %{
        "tools" => [
          %{"name" => "bash", "verify" => "bash --version"},
          %{"name" => "cat", "verify" => "cat --help"}
        ]
      }

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "manifest.json"]),
        Jason.encode!(manifest)
      )

      # Build the image using ImageManager (simulating what build loop does)
      project_name = "test-secure-#{System.unique_integer([:positive])}"

      assert :ok = ImageManager.build_project_image(project_path, project_name)

      # Verify the image
      image_name = ImageManager.project_image_name(project_name)

      assert :ok = ProjectImageBuilder.verify_image(image_name, project_path)

      # Cleanup: remove the test image
      System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)
    end

    @tag :docker
    test "verification catches missing tools", %{project_path: project_path} do
      # Create a Dockerfile without the required tool
      dockerfile = """
      FROM alpine:latest
      """

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "Dockerfile"]),
        dockerfile
      )

      # Create a manifest requiring a tool that won't be there
      manifest = %{
        "tools" => [
          %{"name" => "nonexistent-tool", "verify" => "nonexistent-tool --version"}
        ]
      }

      File.write!(
        Path.join([project_path, ".i-love-you-3000", "manifest.json"]),
        Jason.encode!(manifest)
      )

      project_name = "test-missing-#{System.unique_integer([:positive])}"

      assert :ok = ImageManager.build_project_image(project_path, project_name)

      image_name = ImageManager.project_image_name(project_name)

      # Verification should fail
      assert {:error, {:verification_failed, failures}} =
               ProjectImageBuilder.verify_image(image_name, project_path)

      assert length(failures) == 1
      [{:error, {"nonexistent-tool", _, output}}] = failures
      assert String.contains?(output, "not found")

      # Cleanup
      System.cmd("docker", ["rmi", "-f", image_name], stderr_to_stdout: true)
    end
  end
end
