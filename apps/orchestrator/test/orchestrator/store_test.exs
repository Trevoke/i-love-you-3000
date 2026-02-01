defmodule Orchestrator.StoreTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Store
  alias Orchestrator.Container

  setup do
    test_project_path = Orchestrator.TestHelpers.tmp_dir!("orchestrator_store_test")
    %{test_project_path: test_project_path}
  end

  describe "save_container/2 and load_containers/1" do
    test "saves and loads a container", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )
        |> Container.set_session_id("session-123")

      assert :ok = Store.save_container(test_project_path, container)

      loaded = Store.load_containers(test_project_path)
      assert length(loaded) == 1

      [loaded_container] = loaded
      assert loaded_container.id == container.id
      assert loaded_container.session_id == "session-123"
      assert loaded_container.type == :lead
    end

    test "creates .ilyk3k directory with .gitignore", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      Store.save_container(test_project_path, container)

      store_dir = Path.join(test_project_path, ".ilyk3k")
      assert File.dir?(store_dir)

      gitignore_path = Path.join(store_dir, ".gitignore")
      assert File.exists?(gitignore_path)
      assert File.read!(gitignore_path) =~ "*"
    end

    test "marks running containers as unknown on load", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      {:ok, started} = Container.start(container, "docker-123")
      assert started.status == :running

      Store.save_container(test_project_path, started)

      [loaded] = Store.load_containers(test_project_path)
      assert loaded.status == :unknown
    end

    test "preserves terminated status on load", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      {:ok, started} = Container.start(container, "docker-123")
      {:ok, terminated} = Container.terminate(started, :completed)
      assert terminated.status == :terminated

      Store.save_container(test_project_path, terminated)

      [loaded] = Store.load_containers(test_project_path)
      assert loaded.status == :terminated
    end

    test "saves multiple containers", %{test_project_path: test_project_path} do
      container1 =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      container2 =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :worker,
          bead_id: "bead-1"
        )

      Store.save_container(test_project_path, container1)
      Store.save_container(test_project_path, container2)

      loaded = Store.load_containers(test_project_path)
      assert length(loaded) == 2
    end

    test "updates existing container", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      Store.save_container(test_project_path, container)
      assert [loaded] = Store.load_containers(test_project_path)
      assert loaded.session_id == nil

      updated = Container.set_session_id(container, "new-session")
      Store.save_container(test_project_path, updated)

      [reloaded] = Store.load_containers(test_project_path)
      assert reloaded.session_id == "new-session"
    end
  end

  describe "delete_container/2" do
    test "deletes a container from the store", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )

      Store.save_container(test_project_path, container)
      assert length(Store.load_containers(test_project_path)) == 1

      Store.delete_container(test_project_path, container.id)
      assert Store.load_containers(test_project_path) == []
    end
  end

  describe "get_container/2" do
    test "gets a specific container by ID", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )
        |> Container.set_session_id("session-abc")

      Store.save_container(test_project_path, container)

      assert {:ok, loaded} = Store.get_container(test_project_path, container.id)
      assert loaded.id == container.id
      assert loaded.session_id == "session-abc"
    end

    test "returns error for non-existent container", %{test_project_path: test_project_path} do
      assert {:error, :not_found} = Store.get_container(test_project_path, "non-existent")
    end
  end

  describe "load_containers/1 with no store" do
    test "returns empty list for project with no store" do
      empty_path = Orchestrator.TestHelpers.tmp_dir!("orchestrator_store_empty")
      assert Store.load_containers(empty_path) == []
    end
  end

  describe "conversation history persistence" do
    test "saves and loads messages with container", %{test_project_path: test_project_path} do
      container =
        Container.new(
          project_id: "test-project",
          codebase_path: test_project_path,
          type: :lead
        )
        |> Container.add_message(:user, "Hello")
        |> Container.add_message(:assistant, "Hi there!")

      Store.save_container(test_project_path, container)

      [loaded] = Store.load_containers(test_project_path)
      assert length(loaded.messages) == 2

      [msg1, msg2] = loaded.messages
      assert msg1.role == :user
      assert msg1.content == "Hello"
      assert msg2.role == :assistant
      assert msg2.content == "Hi there!"
    end
  end
end
