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
  Stops the sandbox container associated with this probe.

  Always call this when done to clean up resources.
  """
  @spec stop(t()) :: :ok | {:error, term()}
  def stop(%__MODULE__{supervisor: supervisor, container_id: container_id}) do
    SandboxSupervisor.stop_container(supervisor, container_id)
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
end
