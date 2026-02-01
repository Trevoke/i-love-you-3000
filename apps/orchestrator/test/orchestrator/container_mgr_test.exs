defmodule Orchestrator.ContainerMgrTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ContainerMgr

  defp start_mgr!(name) do
    start_supervised!({ContainerMgr, name: name})
  end

  describe "start_link/1" do
    test "starts the container manager" do
      pid = start_mgr!(:test_container_mgr)
      assert Process.alive?(pid)
    end
  end

  describe "spawn_container/2" do
    test "creates a new container record" do
      pid = start_mgr!(:test_cm_spawn)

      assert {:ok, container} =
               ContainerMgr.spawn_container(pid,
                 project_id: "test-project",
                 codebase_path: "/path/to/code"
               )

      assert container.project_id == "test-project"
      assert container.status == :pending
    end
  end

  describe "list_containers/1" do
    test "returns all containers" do
      pid = start_mgr!(:test_cm_list)

      {:ok, _c1} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code1")

      {:ok, _c2} =
        ContainerMgr.spawn_container(pid, project_id: "p2", codebase_path: "/code2")

      containers = ContainerMgr.list_containers(pid)
      assert length(containers) == 2
    end
  end

  describe "get_container/2" do
    test "returns container by id" do
      pid = start_mgr!(:test_cm_get)

      {:ok, container} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code")

      assert {:ok, found} = ContainerMgr.get_container(pid, container.id)
      assert found.id == container.id
    end

    test "returns error for unknown id" do
      pid = start_mgr!(:test_cm_get_unknown)
      assert {:error, :not_found} = ContainerMgr.get_container(pid, "unknown-id")
    end
  end

  describe "update_container_status/3" do
    test "updates container status" do
      pid = start_mgr!(:test_cm_update)

      {:ok, container} =
        ContainerMgr.spawn_container(pid, project_id: "p1", codebase_path: "/code")

      assert :ok =
               ContainerMgr.update_container_status(pid, container.id, :running,
                 docker_id: "docker-123"
               )

      {:ok, updated} = ContainerMgr.get_container(pid, container.id)
      assert updated.status == :running
      assert updated.docker_id == "docker-123"
    end
  end
end
