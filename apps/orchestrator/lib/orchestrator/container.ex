defmodule Orchestrator.Container do
  @moduledoc """
  Represents a Docker container running a Claude Code instance.
  """

  @type status :: :pending | :running | :idle | :terminated | :unknown
  @type container_type :: :lead | :worker | :image_builder

  @type message :: %{
          role: :user | :assistant,
          content: String.t(),
          at: DateTime.t()
        }

  @type t :: %__MODULE__{
          id: String.t(),
          docker_id: String.t() | nil,
          project_id: String.t(),
          codebase_path: String.t(),
          status: status(),
          type: container_type(),
          session_id: String.t() | nil,
          acceptance_criteria: String.t() | nil,
          started_at: DateTime.t() | nil,
          current_bead: String.t() | nil,
          terminated_reason: atom() | nil,
          messages: [message()]
        }

  defstruct [
    :id,
    :docker_id,
    :project_id,
    :codebase_path,
    :started_at,
    :current_bead,
    :terminated_reason,
    :session_id,
    :acceptance_criteria,
    status: :pending,
    type: :worker,
    messages: []
  ]

  @doc """
  Creates a new container struct with a generated ID.

  ## Options

    * `:project_id` - Required. The project identifier.
    * `:codebase_path` - Required. Path to the codebase.
    * `:type` - Container type: `:lead`, `:worker`, or `:image_builder`. Defaults to `:worker`.
    * `:bead_id` - Optional. Sets `current_bead` for worker containers.
    * `:acceptance_criteria` - Optional. Acceptance criteria for image_builder containers.
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      id: generate_id(),
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      type: Keyword.get(opts, :type, :worker),
      current_bead: Keyword.get(opts, :bead_id),
      acceptance_criteria: Keyword.get(opts, :acceptance_criteria),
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

  @doc """
  Sets the session ID for a lead container.
  """
  @spec set_session_id(t(), String.t()) :: t()
  def set_session_id(%__MODULE__{} = container, session_id) do
    %{container | session_id: session_id}
  end

  @doc """
  Adds a message to the container's conversation history.
  """
  @spec add_message(t(), :user | :assistant, String.t()) :: t()
  def add_message(%__MODULE__{} = container, role, content) when role in [:user, :assistant] do
    message = %{role: role, content: content, at: DateTime.utc_now()}
    %{container | messages: container.messages ++ [message]}
  end

  @doc """
  Marks a container as unknown (used when loading from disk after restart).
  """
  @spec mark_unknown(t()) :: t()
  def mark_unknown(%__MODULE__{status: status} = container) when status in [:running, :pending] do
    %{container | status: :unknown}
  end

  def mark_unknown(%__MODULE__{} = container), do: container
end
