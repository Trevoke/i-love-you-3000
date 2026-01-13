defmodule Orchestrator.ContainerMgr do
  @moduledoc """
  Manages Docker containers running Claude Code instances.
  This module handles the container lifecycle tracking.
  Actual Docker operations are delegated to the Docker client.
  """

  use GenServer

  alias Orchestrator.Container

  defstruct containers: %{}, docker_client: nil

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    docker_client = Keyword.get(opts, :docker_client)
    GenServer.start_link(__MODULE__, %{docker_client: docker_client}, name: name)
  end

  @doc """
  Creates a new container (does not start Docker yet).
  """
  @spec spawn_container(GenServer.server(), keyword()) :: {:ok, Container.t()}
  def spawn_container(server, opts) do
    GenServer.call(server, {:spawn_container, opts})
  end

  @doc """
  Lists all containers.
  """
  @spec list_containers(GenServer.server()) :: [Container.t()]
  def list_containers(server) do
    GenServer.call(server, :list_containers)
  end

  @doc """
  Gets a container by ID.
  """
  @spec get_container(GenServer.server(), String.t()) ::
          {:ok, Container.t()} | {:error, :not_found}
  def get_container(server, container_id) do
    GenServer.call(server, {:get_container, container_id})
  end

  @doc """
  Updates a container's status.
  """
  @spec update_container_status(GenServer.server(), String.t(), atom(), keyword()) ::
          :ok | {:error, term()}
  def update_container_status(server, container_id, status, opts \\ []) do
    GenServer.call(server, {:update_status, container_id, status, opts})
  end

  # Server callbacks

  @impl true
  def init(opts) do
    state = %__MODULE__{
      containers: %{},
      docker_client: opts[:docker_client]
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:spawn_container, opts}, _from, state) do
    container = Container.new(opts)
    new_state = %{state | containers: Map.put(state.containers, container.id, container)}
    {:reply, {:ok, container}, new_state}
  end

  @impl true
  def handle_call(:list_containers, _from, state) do
    {:reply, Map.values(state.containers), state}
  end

  @impl true
  def handle_call({:get_container, id}, _from, state) do
    case Map.fetch(state.containers, id) do
      {:ok, container} -> {:reply, {:ok, container}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:update_status, id, status, opts}, _from, state) do
    case Map.fetch(state.containers, id) do
      {:ok, container} ->
        result =
          case status do
            :running ->
              docker_id = Keyword.get(opts, :docker_id)
              Container.start(container, docker_id)

            :idle ->
              Container.idle(container)

            :terminated ->
              reason = Keyword.get(opts, :reason, :unknown)
              Container.terminate(container, reason)

            invalid_status ->
              {:error, {:invalid_status, invalid_status}}
          end

        case result do
          {:ok, updated} ->
            new_state = %{state | containers: Map.put(state.containers, id, updated)}
            {:reply, :ok, new_state}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end
end
