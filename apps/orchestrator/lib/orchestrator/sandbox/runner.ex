defmodule Orchestrator.Sandbox.Runner do
  @moduledoc """
  Behaviour for running Claude Code in Docker sandbox.
  """

  @type run_opts :: %{
          prompt: String.t(),
          codebase_path: String.t(),
          image: String.t() | nil,
          resume_session: String.t() | nil,
          env: [{String.t(), String.t()}]
        }

  @doc """
  Starts a sandbox container with the given options.
  Returns a reference that can be used for streaming.
  """
  @callback start(run_opts()) :: {:ok, reference()} | {:error, term()}

  @doc """
  Sends input to a running sandbox (for multi-turn conversations).
  The session_id should be the one received from Claude's init message.
  """
  @callback send_input(reference(), String.t(), String.t() | nil) :: :ok | {:error, term()}

  @doc """
  Stops a running sandbox.
  """
  @callback stop(reference()) :: :ok | {:error, term()}
end
