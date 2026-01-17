defmodule Orchestrator.Store do
  @moduledoc """
  Persistent storage for orchestrator state using DETS.

  Per-project storage: `project/.i-love-you-3000/state.dets`
  Global storage: `~/.config/orchestrator/global.dets` (future)

  Stores container records with conversation history for session recovery.
  """

  alias Orchestrator.Container

  @store_dir ".i-love-you-3000"
  @store_file "state.dets"
  @gitignore_content "# Orchestrator state - do not commit\n*\n"

  @doc """
  Loads all containers for a project from DETS storage.
  Marks any :running or :pending containers as :unknown since we can't
  know their actual state after a restart.

  Returns empty list if no store exists yet.
  """
  @spec load_containers(String.t()) :: [Container.t()]
  def load_containers(project_path) do
    with {:ok, table} <- open_table(project_path, :read) do
      containers =
        case :dets.lookup(table, :containers) do
          [{:containers, container_map}] ->
            container_map
            |> Map.values()
            |> Enum.map(&Container.mark_unknown/1)

          [] ->
            []
        end

      :dets.close(table)
      containers
    else
      {:error, _reason} -> []
    end
  end

  @doc """
  Saves a container to the project's DETS store.
  Creates the store directory and .gitignore if they don't exist.
  """
  @spec save_container(String.t(), Container.t()) :: :ok | {:error, term()}
  def save_container(project_path, %Container{} = container) do
    ensure_store_dir(project_path)

    with {:ok, table} <- open_table(project_path, :read_write) do
      # Get existing containers or empty map
      containers =
        case :dets.lookup(table, :containers) do
          [{:containers, map}] -> map
          [] -> %{}
        end

      # Update the container
      updated = Map.put(containers, container.id, container)
      :dets.insert(table, {:containers, updated})
      :dets.close(table)
      :ok
    end
  end

  @doc """
  Deletes a container from the project's DETS store.
  """
  @spec delete_container(String.t(), String.t()) :: :ok | {:error, term()}
  def delete_container(project_path, container_id) do
    with {:ok, table} <- open_table(project_path, :read_write) do
      containers =
        case :dets.lookup(table, :containers) do
          [{:containers, map}] -> map
          [] -> %{}
        end

      updated = Map.delete(containers, container_id)
      :dets.insert(table, {:containers, updated})
      :dets.close(table)
      :ok
    end
  end

  @doc """
  Gets a single container by ID from the store.
  Does NOT mark as unknown - use load_containers for that behavior.
  """
  @spec get_container(String.t(), String.t()) :: {:ok, Container.t()} | {:error, :not_found}
  def get_container(project_path, container_id) do
    with {:ok, table} <- open_table(project_path, :read) do
      result =
        case :dets.lookup(table, :containers) do
          [{:containers, map}] ->
            case Map.fetch(map, container_id) do
              {:ok, container} -> {:ok, container}
              :error -> {:error, :not_found}
            end

          [] ->
            {:error, :not_found}
        end

      :dets.close(table)
      result
    else
      {:error, _} -> {:error, :not_found}
    end
  end

  # Private functions

  defp store_path(project_path) do
    Path.join([project_path, @store_dir, @store_file])
  end

  defp store_dir(project_path) do
    Path.join(project_path, @store_dir)
  end

  defp ensure_store_dir(project_path) do
    dir = store_dir(project_path)

    unless File.exists?(dir) do
      File.mkdir_p!(dir)
      # Create .gitignore to prevent committing state
      gitignore_path = Path.join(dir, ".gitignore")
      File.write!(gitignore_path, @gitignore_content)
    end
  end

  defp open_table(project_path, access) do
    path = store_path(project_path) |> String.to_charlist()

    case :dets.open_file(:orchestrator_store, file: path, access: access, type: :set) do
      {:ok, table} -> {:ok, table}
      {:error, reason} -> {:error, reason}
    end
  end
end
