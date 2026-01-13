defmodule Orchestrator.Sandbox.PortRunner do
  @moduledoc """
  Runs Claude Code in Docker sandbox using Erlang ports for I/O streaming.

  Uses: docker sandbox run claude --input-format stream-json --output-format stream-json
  """

  @behaviour Orchestrator.Sandbox.Runner

  require Logger

  defstruct [:port, :ref, :owner, :session_id, :status]

  @spec start(Orchestrator.Sandbox.Runner.run_opts()) :: {:ok, reference()} | {:error, term()}
  @impl true
  def start(opts) do
    ref = make_ref()
    owner = self()

    {cmd, args} = build_command(opts)

    # Validate docker executable exists
    case System.find_executable(cmd) do
      nil ->
        {:error, :docker_not_found}

      docker_path ->
        port_opts = [
          :binary,
          :exit_status,
          :use_stdio,
          :stderr_to_stdout,
          args: args
        ]

        try do
          port = Port.open({:spawn_executable, docker_path}, port_opts)

          state = %__MODULE__{
            port: port,
            ref: ref,
            owner: owner,
            session_id: nil,
            status: :running
          }

          # Store state in process dictionary for now
          Process.put({__MODULE__, ref}, state)

          {:ok, ref}
        rescue
          e -> {:error, {:port_open_failed, inspect(e)}}
        end
    end
  end

  @spec send_input(reference(), String.t()) :: :ok | {:error, term()}
  @impl true
  def send_input(ref, message) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{port: port, status: :running} ->
        json = Jason.encode!(%{"type" => "user", "message" => message})
        Port.command(port, json <> "\n")
        :ok

      nil ->
        {:error, :runner_not_found}

      %__MODULE__{status: status} ->
        {:error, {:runner_not_running, status}}
    end
  end

  @spec stop(reference()) :: :ok | {:error, term()}
  @impl true
  def stop(ref) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{port: port} = state ->
        Port.close(port)
        Process.put({__MODULE__, ref}, %{state | status: :stopped})
        :ok

      nil ->
        {:error, :runner_not_found}
    end
  end

  @doc """
  Builds the docker sandbox command and arguments.
  """
  @spec build_command(map()) :: {String.t(), [String.t()]}
  def build_command(opts) do
    args = [
      "sandbox", "run", "claude",
      "--input-format", "stream-json",
      "--output-format", "stream-json",
      "-w", opts.codebase_path,
      "-p", opts.prompt
    ]

    args =
      if opts[:resume_session] do
        args ++ ["--resume", opts.resume_session]
      else
        args
      end

    args =
      Enum.reduce(opts[:env] || [], args, fn {key, value}, acc ->
        acc ++ ["-e", "#{key}=#{value}"]
      end)

    {"docker", args}
  end
end
