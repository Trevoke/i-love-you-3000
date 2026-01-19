defmodule Orchestrator.Sandbox.ImageManagerTest do
  use ExUnit.Case, async: false

  alias Orchestrator.Sandbox.ImageManager

  describe "default_image/0" do
    test "returns the default image name" do
      assert ImageManager.default_image() == "orchestrator-agent"
    end
  end

  describe "image_exists?/1" do
    test "returns true for an image that exists" do
      # The base claude-code image should always exist
      assert ImageManager.image_exists?("docker/sandbox-templates:claude-code")
    end

    test "returns false for an image that does not exist" do
      refute ImageManager.image_exists?("nonexistent-image-#{System.unique_integer()}")
    end
  end

  describe "project_image_name/1" do
    test "returns project-specific image name" do
      assert ImageManager.project_image_name("my-project") == "orchestrator-agent-my-project"
    end

    test "sanitizes project name for docker" do
      assert ImageManager.project_image_name("My Project!") == "orchestrator-agent-my-project"
    end
  end

  describe "project_dockerfile_path/1" do
    test "returns path to project Dockerfile" do
      assert ImageManager.project_dockerfile_path("/path/to/project") ==
               "/path/to/project/.i-love-you-3000/Dockerfile"
    end
  end

  describe "project_image_exists?/1" do
    test "returns false when project has no custom image" do
      refute ImageManager.project_image_exists?("nonexistent-project-#{System.unique_integer()}")
    end
  end

  describe "ensure_image/1" do
    test "returns :ok when image already exists" do
      # Use a known-existing image
      assert :ok = ImageManager.ensure_image("docker/sandbox-templates:claude-code")
    end

    test "builds image when it does not exist" do
      # This test actually builds the orchestrator-agent image
      # Delete it first to ensure we test the build path
      System.cmd("docker", ["rmi", "-f", "orchestrator-agent"], stderr_to_stdout: true)

      # Ensure it doesn't exist
      refute ImageManager.image_exists?("orchestrator-agent")

      # ensure_image should build it
      assert :ok = ImageManager.ensure_image("orchestrator-agent")

      # Now it should exist
      assert ImageManager.image_exists?("orchestrator-agent")
    end
  end
end
