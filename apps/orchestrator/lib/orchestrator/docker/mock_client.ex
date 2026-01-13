defmodule Orchestrator.Docker.MockClient do
  @moduledoc """
  Mock Docker client for testing.
  """

  @behaviour Orchestrator.Docker.Client

  @impl true
  def create_container(_opts) do
    container_id = "mock-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    {:ok, container_id}
  end

  @impl true
  def start_container(_container_id) do
    :ok
  end

  @impl true
  def stop_container(_container_id) do
    :ok
  end

  @impl true
  def remove_container(_container_id) do
    :ok
  end

  @impl true
  def get_logs(_container_id, _opts) do
    {:ok, "Mock logs"}
  end
end
