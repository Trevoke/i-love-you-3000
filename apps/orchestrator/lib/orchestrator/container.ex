defmodule Orchestrator.Container do
  @moduledoc """
  Represents a Docker container running a Claude Code instance.
  """

  @type status :: :pending | :running | :idle | :terminated

  @type t :: %__MODULE__{
          id: String.t(),
          docker_id: String.t() | nil,
          project_id: String.t(),
          codebase_path: String.t(),
          status: status(),
          started_at: DateTime.t() | nil,
          current_bead: String.t() | nil,
          terminated_reason: atom() | nil
        }

  defstruct [
    :id,
    :docker_id,
    :project_id,
    :codebase_path,
    :started_at,
    :current_bead,
    :terminated_reason,
    status: :pending
  ]

  @doc """
  Creates a new container struct with a generated ID.
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      id: generate_id(),
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      status: :pending
    }
  end

  defp generate_id do
    "agent-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
  end

  @doc """
  Transitions container to running state.
  """
  @spec start(t(), String.t()) :: {:ok, t()} | {:error, String.t()}
  def start(%__MODULE__{status: :pending} = container, docker_id) do
    {:ok, %{container | status: :running, docker_id: docker_id, started_at: DateTime.utc_now()}}
  end

  def start(%__MODULE__{status: status}, _docker_id) do
    {:error, "cannot start container in #{status} state"}
  end

  @doc """
  Transitions container to idle state.
  """
  @spec idle(t()) :: {:ok, t()} | {:error, String.t()}
  def idle(%__MODULE__{status: :running} = container) do
    {:ok, %{container | status: :idle, current_bead: nil}}
  end

  def idle(%__MODULE__{status: status}) do
    {:error, "cannot idle container in #{status} state"}
  end

  @doc """
  Transitions container to terminated state.
  """
  @spec terminate(t(), atom()) :: {:ok, t()}
  def terminate(%__MODULE__{} = container, reason) do
    {:ok, %{container | status: :terminated, terminated_reason: reason}}
  end
end
