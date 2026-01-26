defmodule Orchestrator.Sandbox.PortRunner do
  @moduledoc """
  Runs Claude Code in Docker sandbox using ExPTY for pseudo-terminal support.

  Uses: docker sandbox run [sandbox-options] claude [claude-options]

  ## Prerequisites

  Before using this runner, authenticate once per project:

      docker sandbox run -w /path/to/project claude /login

  This stores credentials in the sandbox that persist across sessions.

  ## Example command

      docker sandbox run --credentials sandbox -w /path claude --output-format stream-json --verbose -p "prompt"
  """

  @behaviour Orchestrator.Sandbox.Runner

  require Logger

  defstruct [:pty, :ref, :owner, :session_id, :status]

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
        Logger.info("Spawning PTY: #{docker_path} #{Enum.join(args, " ")}")

        try do
          # ExPTY expects anonymous functions, not MFA tuples
          on_data_fn = fn _expty, _pid, data ->
            Logger.info(
              "PTY callback: received #{byte_size(data)} bytes, sending to #{inspect(owner)}"
            )

            send(owner, {:pty_data, ref, data})
          end

          on_exit_fn = fn _expty, _pid, exit_code, signal ->
            Logger.info("PTY exit callback: code=#{exit_code}, signal=#{inspect(signal)}")
            send(owner, {:pty_exit, ref, exit_code})
          end

          case ExPTY.spawn(docker_path, args,
                 on_data: on_data_fn,
                 on_exit: on_exit_fn
               ) do
            {:ok, pty} ->
              Logger.info("PTY spawned successfully")

              state = %__MODULE__{
                pty: pty,
                ref: ref,
                owner: owner,
                session_id: nil,
                status: :running
              }

              # Store state in process dictionary for now
              Process.put({__MODULE__, ref}, state)

              {:ok, ref}

            {:error, reason} ->
              Logger.error("PTY spawn failed: #{inspect(reason)}")
              {:error, {:pty_spawn_failed, reason}}
          end
        rescue
          e ->
            Logger.error("PTY spawn exception: #{inspect(e)}")
            {:error, {:pty_spawn_failed, inspect(e)}}
        end
    end
  end

  @spec send_input(reference(), String.t(), String.t() | nil) :: :ok | {:error, term()}
  @impl true
  def send_input(ref, message, session_id \\ nil) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{pty: pty, status: :running} ->
        json = format_input_message(message, session_id)
        ExPTY.write(pty, json <> "\n")
        :ok

      nil ->
        {:error, :runner_not_found}

      %__MODULE__{status: status} ->
        {:error, {:runner_not_running, status}}
    end
  end

  @doc """
  Formats a user message for stream-json input to Claude Code.
  Uses the session_id from the init message for conversation continuity.
  """
  @spec format_input_message(String.t(), String.t() | nil) :: String.t()
  def format_input_message(message, session_id \\ nil) do
    Jason.encode!(%{
      "type" => "user",
      "message" => %{
        "role" => "user",
        "content" => message
      },
      "session_id" => session_id || "default",
      "parent_tool_use_id" => nil
    })
  end

  # SIGTERM signal number (15 on most Unix systems)
  @sigterm 15

  @spec stop(reference()) :: :ok | {:error, term()}
  @impl true
  def stop(ref) do
    case Process.get({__MODULE__, ref}) do
      %__MODULE__{pty: pty} = state ->
        ExPTY.kill(pty, @sigterm)
        Process.put({__MODULE__, ref}, %{state | status: :stopped})
        :ok

      nil ->
        {:error, :runner_not_found}
    end
  end

  @default_template "orchestrator-agent"

  # Workaround for Docker sandbox credential persistence bug (docker/for-mac#7827)
  # Docker sandbox stores credentials in container filesystem instead of persistent volume.
  # When we create fresh sandboxes (needed for template switching), credentials are lost.
  # We mount a persistent volume and use entrypoint scripts to backup/restore credentials.
  # TODO: Remove this workaround when docker/for-mac#7827 is fixed.
  @credential_volume "orchestrator-claude-credentials"
  @credential_mount_path "/claude-creds-backup"

  @doc """
  Builds the docker sandbox command and arguments.

  The correct flag order is:
  - docker sandbox run [sandbox-options] claude [claude-options]
  - Sandbox options: --template, --credentials, -w, -v, -e (before "claude")
  - Claude options: --output-format, --verbose, --resume, -p (after "claude")
  - --verbose is REQUIRED with --output-format stream-json
  """
  @spec build_command(map()) :: {String.t(), [String.t()]}
  def build_command(opts) do
    # Sandbox options (before "claude")
    # Uses "sandbox" credentials - user must run `/login` once per project first
    template = opts[:image] || @default_template

    # Generate unique sandbox name to prevent reusing old sandboxes with different templates
    timestamp = System.system_time(:millisecond)
    sandbox_name = "orchestrator-#{timestamp}"

    sandbox_args = [
      "sandbox",
      "run",
      "--name",
      sandbox_name,
      "--template",
      template,
      "--credentials",
      "sandbox",
      "-w",
      opts.codebase_path,
      # Workaround for docker/for-mac#7827: mount persistent volume for credential backup
      "-v",
      "#{@credential_volume}:#{@credential_mount_path}"
    ]

    # Add volume mounts as sandbox options
    sandbox_args =
      Enum.reduce(opts[:volumes] || [], sandbox_args, fn {host_path, container_path}, acc ->
        acc ++ ["-v", "#{host_path}:#{container_path}"]
      end)

    # Add environment variables as sandbox options
    sandbox_args =
      Enum.reduce(opts[:env] || [], sandbox_args, fn {key, value}, acc ->
        acc ++ ["-e", "#{key}=#{value}"]
      end)

    # Claude options (after "claude")
    claude_args = [
      "claude",
      "--input-format",
      "stream-json",
      "--output-format",
      "stream-json",
      "--verbose"
    ]

    # Add system prompt if provided
    claude_args =
      if opts[:system_prompt] && opts[:system_prompt] != "" do
        claude_args ++ ["--append-system-prompt", opts.system_prompt]
      else
        claude_args
      end

    # Add resume session if provided
    claude_args =
      if opts[:resume_session] do
        claude_args ++ ["--resume", opts.resume_session]
      else
        claude_args
      end

    # Prompt always comes last
    claude_args = claude_args ++ ["-p", opts.prompt]

    {"docker", sandbox_args ++ claude_args}
  end
end
