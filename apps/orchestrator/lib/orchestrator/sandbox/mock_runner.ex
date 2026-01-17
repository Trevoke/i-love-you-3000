defmodule Orchestrator.Sandbox.MockRunner do
  @moduledoc """
  Mock sandbox runner for testing.
  Simulates Claude Code sandbox behavior without Docker.
  """

  @behaviour Orchestrator.Sandbox.Runner

  use Agent

  @type sandbox_ref :: reference()
  @type sandbox_opts :: %{
          required(:prompt) => String.t(),
          required(:codebase_path) => String.t(),
          required(:image) => String.t() | nil,
          required(:resume_session) => String.t() | nil,
          required(:env) => list(),
          optional(:volumes) => [{String.t(), String.t()}],
          optional(:system_prompt) => String.t() | nil
        }

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(_opts) do
    Agent.start_link(fn -> %{} end, name: __MODULE__)
  end

  @impl true
  @spec start(sandbox_opts()) :: {:ok, sandbox_ref()}
  def start(opts) do
    ref = make_ref()

    state = %{
      opts: opts,
      prompt: opts.prompt,
      codebase_path: opts.codebase_path,
      messages: generate_mock_messages(opts),
      status: :running
    }

    ensure_started()
    Agent.update(__MODULE__, &Map.put(&1, ref, state))
    {:ok, ref}
  end

  @doc """
  Test helper: get the opts that were passed to start() for a sandbox.
  """
  @spec get_opts(sandbox_ref()) :: map() | nil
  def get_opts(ref) do
    ensure_started()

    Agent.get(__MODULE__, fn state ->
      get_in(state, [ref, :opts])
    end)
  end

  @impl true
  @spec send_input(sandbox_ref(), String.t(), String.t() | nil) :: :ok | {:error, :not_found}
  def send_input(ref, message, _session_id \\ nil) do
    ensure_started()

    Agent.get_and_update(__MODULE__, fn state ->
      if Map.has_key?(state, ref) do
        new_state =
          update_in(state, [ref, :messages], &(&1 ++ [%{"type" => "user", "message" => message}]))

        {:ok, new_state}
      else
        {{:error, :not_found}, state}
      end
    end)
  end

  @impl true
  @spec stop(sandbox_ref()) :: :ok
  def stop(ref) do
    ensure_started()
    Agent.update(__MODULE__, &Map.delete(&1, ref))
    :ok
  end

  @doc """
  Test helper: get simulated messages for a sandbox.
  """
  @spec get_messages(sandbox_ref()) :: list(map())
  def get_messages(ref) do
    ensure_started()

    Agent.get(__MODULE__, fn state ->
      get_in(state, [ref, :messages]) || []
    end)
  end

  @spec ensure_started() :: :ok
  defp ensure_started do
    case Agent.start_link(fn -> %{} end, name: __MODULE__) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  defp generate_mock_messages(opts) do
    [
      %{"type" => "system", "subtype" => "init", "session_id" => generate_session_id()},
      %{
        "type" => "assistant",
        "message" => %{"content" => [%{"type" => "text", "text" => "Working on: #{opts.prompt}"}]}
      },
      %{"type" => "result", "subtype" => "success", "num_turns" => 1}
    ]
  end

  defp generate_session_id do
    "mock-session-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  end
end
