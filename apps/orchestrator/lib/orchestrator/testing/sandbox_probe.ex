defmodule Orchestrator.Testing.SandboxProbe do
  @moduledoc """
  Interactive observability tooling for debugging sandbox behavior.

  Allows Claude (via project_eval) to spawn sandboxes, interact with them,
  and verify they have the correct configuration and behavior.

  ## Example

      {:ok, probe} = SandboxProbe.spawn(
        supervisor: Orchestrator.SandboxSupervisor,
        project_id: "my-project",
        codebase_path: "/path/to/project"
      )

      {:ok, response} = SandboxProbe.chat(probe, "What skills do you have?")
      :ok = SandboxProbe.stop(probe)
  """

  alias Orchestrator.SandboxSupervisor

  defstruct [:container_id, :supervisor, :config, :pubsub, :project_id]

  @type t :: %__MODULE__{
          container_id: String.t(),
          supervisor: GenServer.server(),
          config: map(),
          pubsub: atom() | nil,
          project_id: String.t()
        }

  @doc """
  Spawns a new sandbox and returns a probe for interacting with it.

  ## Options

    * `:supervisor` - The SandboxSupervisor to use (required)
    * `:project_id` - Project identifier (required)
    * `:codebase_path` - Path to the project codebase (required)
    * `:agent_config` - Agent config name to load (optional)
    * `:skills` - List of skill names to load (optional)
    * `:pubsub` - Phoenix PubSub for receiving responses (optional)
  """
  @spec spawn(keyword()) :: {:ok, t()} | {:error, term()}
  def spawn(opts) do
    supervisor = Keyword.fetch!(opts, :supervisor)
    project_id = Keyword.fetch!(opts, :project_id)
    codebase_path = Keyword.fetch!(opts, :codebase_path)
    agent_config = Keyword.get(opts, :agent_config)
    pubsub = Keyword.get(opts, :pubsub)

    spawn_opts = [
      project_id: project_id,
      codebase_path: codebase_path,
      initial_message: "You are being probed for testing. Respond with 'ready' when initialized.",
      agent_config: agent_config,
      env: []
    ]

    config = %{
      project_id: project_id,
      codebase_path: codebase_path,
      agent_config: agent_config,
      skills: Keyword.get(opts, :skills, [])
    }

    case SandboxSupervisor.spawn_lead(supervisor, spawn_opts) do
      {:ok, container} ->
        probe = %__MODULE__{
          container_id: container.id,
          supervisor: supervisor,
          config: config,
          pubsub: pubsub,
          project_id: project_id
        }

        {:ok, probe}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Returns the configuration that was used to spawn this probe.

  Useful for verifying the sandbox was configured as expected.
  """
  @spec get_config(t()) :: map()
  def get_config(%__MODULE__{config: config}), do: config

  @doc """
  Returns the current container state from the supervisor.

  Useful for checking container status, messages, session_id, etc.
  """
  @spec get_container(t()) :: {:ok, Orchestrator.Container.t()} | {:error, term()}
  def get_container(%__MODULE__{supervisor: supervisor, container_id: container_id}) do
    SandboxSupervisor.get_container(supervisor, container_id)
  end

  @doc """
  Stops the sandbox container associated with this probe.

  Always call this when done to clean up resources.
  """
  @spec stop(t()) :: :ok | {:error, term()}
  def stop(%__MODULE__{supervisor: supervisor, container_id: container_id}) do
    SandboxSupervisor.stop_container(supervisor, container_id)
  end

  @doc """
  Returns true if the sandbox container is still running.
  """
  @spec alive?(t()) :: boolean()
  def alive?(%__MODULE__{} = probe) do
    case get_container(probe) do
      {:ok, container} -> container.status == :running
      {:error, _} -> false
    end
  end

  @doc """
  Returns the session_id of the sandbox, if one has been assigned.

  Session IDs are assigned by Claude Code after initialization.
  """
  @spec session_id(t()) :: String.t() | nil
  def session_id(%__MODULE__{} = probe) do
    case get_container(probe) do
      {:ok, container} -> container.session_id
      {:error, _} -> nil
    end
  end

  @doc """
  Executes a shell command inside the container and returns the output.

  ## Examples

      {:ok, output} = SandboxProbe.exec(probe, "ls -la ~/.claude/")
      {:ok, env} = SandboxProbe.exec(probe, "env | grep CLAUDE")
      {:ok, content} = SandboxProbe.exec(probe, "cat /project/.claude/skills/brainstorming/SKILL.md")
  """
  @spec exec(t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def exec(%__MODULE__{container_id: container_id}, command) do
    case System.cmd("docker", ["exec", container_id, "sh", "-c", command], stderr_to_stdout: true) do
      {output, 0} -> {:ok, String.trim(output)}
      {output, code} -> {:error, {:exit_code, code, output}}
    end
  rescue
    e in ErlangError ->
      {:error, {:system_error, e}}
  end

  @doc """
  Sends a chat message to the sandbox and waits for a response.

  Subscribes to PubSub to receive the assistant's response.

  ## Options

    * `:timeout` - Maximum time to wait for response in milliseconds (default: 30000)

  ## Examples

      {:ok, response} = SandboxProbe.chat(probe, "What skills do you have?")
      String.contains?(response, "brainstorming")
  """
  @spec chat(t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def chat(%__MODULE__{} = probe, message, opts \\ []) do
    %{
      supervisor: supervisor,
      container_id: container_id,
      pubsub: pubsub,
      project_id: project_id
    } = probe

    timeout = Keyword.get(opts, :timeout, 30_000)

    if pubsub do
      # Subscribe to sandbox output for this project
      topic = "sandbox:#{project_id}"
      Phoenix.PubSub.subscribe(pubsub, topic)

      # Send the message
      case SandboxSupervisor.send_to_lead(supervisor, container_id, message) do
        :ok ->
          # Wait for assistant response
          receive_response(container_id, timeout)

        {:error, reason} ->
          {:error, reason}
      end
    else
      # No PubSub configured - send message but can't receive response
      case SandboxSupervisor.send_to_lead(supervisor, container_id, message) do
        :ok -> {:error, :no_pubsub}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp receive_response(container_id, timeout) do
    receive do
      {:sandbox_output, ^container_id,
       %{"type" => "assistant", "message" => %{"content" => content}}} ->
        # Extract text from content blocks
        text =
          content
          |> Enum.filter(&(&1["type"] == "text"))
          |> Enum.map(& &1["text"])
          |> Enum.join("")

        {:ok, text}

      {:sandbox_output, ^container_id, %{"type" => "result"}} ->
        # Claude finished without text response
        {:ok, ""}

      {:sandbox_output, ^container_id, _other} ->
        # Other message types (system, tool use, etc) - keep waiting
        receive_response(container_id, timeout)
    after
      timeout ->
        {:error, :timeout}
    end
  end
end
