defmodule Orchestrator.ContainerTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Container

  describe "new/1" do
    test "creates a container with defaults" do
      container = Container.new(project_id: "my-project", codebase_path: "/path/to/code")

      assert container.project_id == "my-project"
      assert container.codebase_path == "/path/to/code"
      assert container.status == :pending
      assert container.id != nil
      assert container.current_bead == nil
    end
  end

  describe "status transitions" do
    test "can transition from pending to running" do
      container = Container.new(project_id: "p1", codebase_path: "/code")
      assert {:ok, updated} = Container.start(container, "docker-123")
      assert updated.status == :running
      assert updated.docker_id == "docker-123"
    end

    test "can transition from running to idle" do
      container =
        Container.new(project_id: "p1", codebase_path: "/code")
        |> then(fn c -> %{c | status: :running, docker_id: "docker-123"} end)

      assert {:ok, updated} = Container.idle(container)
      assert updated.status == :idle
    end

    test "can transition to terminated" do
      container =
        Container.new(project_id: "p1", codebase_path: "/code")
        |> then(fn c -> %{c | status: :running, docker_id: "docker-123"} end)

      assert {:ok, updated} = Container.terminate(container, :completed)
      assert updated.status == :terminated
      assert updated.terminated_reason == :completed
    end
  end

  describe "container types" do
    test "creates lead container" do
      container =
        Container.new(
          project_id: "p1",
          codebase_path: "/code",
          type: :lead
        )

      assert container.type == :lead
    end

    test "creates worker container" do
      container =
        Container.new(
          project_id: "p1",
          codebase_path: "/code",
          type: :worker,
          bead_id: "bd-123"
        )

      assert container.type == :worker
      assert container.current_bead == "bd-123"
    end

    test "creates image_builder container" do
      container =
        Container.new(
          project_id: "p1",
          codebase_path: "/code",
          type: :image_builder,
          acceptance_criteria: "must run mix commands"
        )

      assert container.type == :image_builder
      assert container.acceptance_criteria == "must run mix commands"
    end

    test "defaults to worker type" do
      container = Container.new(project_id: "p1", codebase_path: "/code")
      assert container.type == :worker
    end
  end
end
