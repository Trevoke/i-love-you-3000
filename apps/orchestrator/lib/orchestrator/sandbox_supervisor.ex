defmodule Orchestrator.SandboxSupervisor do
  @moduledoc """
  Manages sandbox container lifecycles.
  Spawns workers for beads, lead agents for user chat, and image-builders.
  """

  use GenServer
  require Logger

  alias Orchestrator.AgentConfig
  alias Orchestrator.Container
  alias Orchestrator.Sandbox.ImageManager
  alias Orchestrator.Store

  @blackboard_port Application.compile_env(:orchestrator, :blackboard_port, 4003)

  @blackboard_prompt_fragment """

  ## Shared Knowledge Base (Blackboard)

  You have access to a shared knowledge base via MCP tools (blackboard_search, blackboard_read,
  blackboard_post, blackboard_update). Other agents working in parallel can also read and write to it.

  Before starting work:
  1. Read your AGENT_CONTAINER_ID environment variable — use it as your source and subscriber_id.
  2. Search the blackboard for knowledge relevant to your task (e.g. "pipeline", "test", "config").

  Before reading a file to understand how something works:
  - Search the blackboard first. Another agent may have already summarized the module, pattern,
    or architectural decision you're looking for. This saves you from re-reading large files.

  During work:
  - When you finish understanding a complex module or subsystem, post a summary to the blackboard
    so other agents don't have to re-read the same files.
  - Post conventions, patterns, gotchas, and decisions that affect other agents' work.

  The MCP server instructions have full details on when and how to use each tool.
  """

  defstruct [:runner, :pubsub, containers: %{}, sandbox_refs: %{}, output_buffers: %{}]

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    runner = Keyword.fetch!(opts, :runner)
    pubsub = Keyword.get(opts, :pubsub)
    GenServer.start_link(__MODULE__, %{runner: runner, pubsub: pubsub}, name: name)
  end

  def spawn_worker(server, opts), do: GenServer.call(server, {:spawn_worker, opts})
  def spawn_lead(server, opts), do: GenServer.call(server, {:spawn_lead, opts})
  def spawn_image_builder(server, opts), do: GenServer.call(server, {:spawn_image_builder, opts})

  def send_to_lead(server, container_id, message),
    do: GenServer.call(server, {:send_to_lead, container_id, message})

  def stop_container(server, container_id),
    do: GenServer.call(server, {:stop_container, container_id})

  def list_containers(server), do: GenServer.call(server, :list_containers)

  def get_container(server, container_id),
    do: GenServer.call(server, {:get_container, container_id})

  @doc """
  Resumes a stopped agent with a correction message.
  Uses the agent's session_id to continue the conversation.
  """
  @spec resume_agent(pid() | atom(), String.t(), String.t()) :: :ok | {:error, term()}
  def resume_agent(server, container_id, message),
    do: GenServer.call(server, {:resume_agent, container_id, message})

  @doc """
  Sends a message to a running agent without stopping it.
  The message is injected into the agent's stdin via stream-json format.
  """
  @spec steer_agent(pid() | atom(), String.t(), String.t()) :: :ok | {:error, term()}
  def steer_agent(server, container_id, message),
    do: GenServer.call(server, {:steer_agent, container_id, message})

  # Server callbacks

  @impl true
  def init(opts) do
    state = %__MODULE__{
      runner: opts.runner,
      pubsub: opts[:pubsub],
      containers: %{},
      sandbox_refs: %{}
    }

    {:ok, state, {:continue, :ensure_image}}
  end

  @impl true
  def handle_continue(:ensure_image, state) do
    # Ensure the orchestrator-agent Docker image exists, building if needed.
    # This runs after init completes, so it doesn't block supervisor startup.
    case ImageManager.ensure_image() do
      :ok ->
        seed_credential_volume()
        {:noreply, state}

      {:error, reason} ->
        Logger.error("Failed to build orchestrator-agent image: #{inspect(reason)}")
        {:stop, {:image_build_failed, reason}, state}
    end
  end

  @impl true
  def handle_call({:spawn_worker, opts}, _from, state) do
    project_id = Keyword.fetch!(opts, :project_id)
    codebase_path = Keyword.fetch!(opts, :codebase_path)

    container =
      Container.new(
        project_id: project_id,
        codebase_path: codebase_path,
        type: :worker,
        bead_id: Keyword.fetch!(opts, :bead_id)
      )

    # Select image: use explicit image if provided, otherwise auto-detect via ImageManager
    image = Keyword.get(opts, :image) || ImageManager.image_for_project(project_id)
    context_prompt = Keyword.get(opts, :context_prompt, "")

    # Load agent config if specified, looking in project's .ilyk3k/agents/
    {system_prompt, skill_volumes} =
      case Keyword.get(opts, :agent_config) do
        nil ->
          {nil, []}

        config_name ->
          case AgentConfig.load(config_name, codebase_path) do
            {:ok, config} ->
              volumes = build_skill_volumes(config.skills, codebase_path)
              {config.system_prompt, volumes}

            {:error, _} ->
              {nil, []}
          end
      end

    prompt = build_worker_prompt(opts, context_prompt)
    system_prompt = append_blackboard_instructions(system_prompt)

    env = Keyword.get(opts, :env, []) ++ [{"AGENT_CONTAINER_ID", container.id}]

    run_opts = %{
      prompt: prompt,
      codebase_path: container.codebase_path,
      image: image,
      resume_session: nil,
      volumes: default_volumes() ++ skill_volumes,
      system_prompt: system_prompt,
      env: env
    }

    # Generate MCP config for blackboard
    mcp_config_path = generate_mcp_config(codebase_path, project_id)
    run_opts = Map.put(run_opts, :mcp_config_path, mcp_config_path)

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))

        new_state = %{
          state
          | containers: Map.put(state.containers, container.id, started),
            sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }

        broadcast_event(state.pubsub, started.project_id, {:agent_spawned, started})
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:spawn_lead, opts}, _from, state) do
    codebase_path = Keyword.fetch!(opts, :codebase_path)
    project_id = Keyword.fetch!(opts, :project_id)
    initial_message = Keyword.fetch!(opts, :initial_message)

    # Check for existing lead with session_id to resume
    existing_session = find_existing_lead_session(state, project_id)
    resume_session = Keyword.get(opts, :resume_session) || existing_session

    container =
      Container.new(
        project_id: project_id,
        codebase_path: codebase_path,
        type: :lead
      )

    # Load agent config if specified, looking in project's .ilyk3k/agents/
    {system_prompt, skill_volumes} =
      case Keyword.get(opts, :agent_config) do
        nil ->
          {nil, []}

        config_name ->
          case AgentConfig.load(config_name, codebase_path) do
            {:ok, config} ->
              volumes = build_skill_volumes(config.skills, codebase_path)
              {config.system_prompt, volumes}

            {:error, _} ->
              {nil, []}
          end
      end

    system_prompt = append_blackboard_instructions(system_prompt)

    env = Keyword.get(opts, :env, []) ++ [{"AGENT_CONTAINER_ID", container.id}]

    run_opts = %{
      prompt: initial_message,
      codebase_path: container.codebase_path,
      image: nil,
      resume_session: resume_session,
      volumes: default_volumes() ++ skill_volumes,
      system_prompt: system_prompt,
      env: env
    }

    # Generate MCP config for blackboard
    mcp_config_path = generate_mcp_config(codebase_path, project_id)
    run_opts = Map.put(run_opts, :mcp_config_path, mcp_config_path)

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))
        # Record the initial message
        with_message = Container.add_message(started, :user, initial_message)

        new_state = %{
          state
          | containers: Map.put(state.containers, container.id, with_message),
            sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }

        broadcast_event(state.pubsub, with_message.project_id, {:agent_spawned, with_message})
        {:reply, {:ok, with_message}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:spawn_image_builder, opts}, _from, state) do
    container =
      Container.new(
        project_id: Keyword.fetch!(opts, :project_id),
        codebase_path: Keyword.fetch!(opts, :codebase_path),
        type: :image_builder,
        acceptance_criteria: Keyword.fetch!(opts, :acceptance_criteria)
      )

    prompt = build_image_builder_prompt(opts)

    run_opts = %{
      prompt: prompt,
      codebase_path: container.codebase_path,
      image: nil,
      resume_session: nil,
      env: Keyword.get(opts, :env, []),
      volumes: default_volumes()
    }

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))

        new_state = %{
          state
          | containers: Map.put(state.containers, container.id, started),
            sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }

        broadcast_event(state.pubsub, started.project_id, {:agent_spawned, started})
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:send_to_lead, container_id, message}, _from, state) do
    case Map.fetch(state.sandbox_refs, container_id) do
      {:ok, _ref} ->
        # Sandbox is running but Claude Code exits after -p prompt,
        # so we need to resume instead of sending to stdin.
        # Get the container and resume with the same session_id.
        case Map.fetch(state.containers, container_id) do
          {:ok, container} ->
            resume_and_reply(state, container, message)

          :error ->
            {:reply, {:error, :not_found}, state}
        end

      :error ->
        # Sandbox exited - check if we have a terminated container to resume
        case Map.fetch(state.containers, container_id) do
          {:ok, container} when container.session_id != nil ->
            # Resume the conversation with a new sandbox
            resume_and_reply(state, container, message)

          _ ->
            {:reply, {:error, :not_found}, state}
        end
    end
  end

  @impl true
  def handle_call({:stop_container, container_id}, _from, state) do
    case Map.fetch(state.sandbox_refs, container_id) do
      {:ok, ref} ->
        state.runner.stop(ref)
        container = Map.fetch!(state.containers, container_id)
        {:ok, terminated} = Container.terminate(container, :stopped)

        # Persist terminated state
        Store.save_container(container.codebase_path, terminated)

        new_state = %{
          state
          | containers: Map.put(state.containers, container_id, terminated),
            sandbox_refs: Map.delete(state.sandbox_refs, container_id)
        }

        broadcast_event(state.pubsub, container.project_id, {:agent_stopped, container_id})
        {:reply, :ok, new_state}

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call(:list_containers, _from, state) do
    {:reply, Map.values(state.containers), state}
  end

  @impl true
  def handle_call({:get_container, container_id}, _from, state) do
    case Map.fetch(state.containers, container_id) do
      {:ok, container} -> {:reply, {:ok, container}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:resume_agent, container_id, message}, _from, state) do
    case Map.get(state.containers, container_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      %{session_id: nil} ->
        {:reply, {:error, :no_session}, state}

      %{session_id: session_id, codebase_path: codebase_path, project_id: project_id} = container ->
        # Spawn a new agent that resumes the session
        run_opts = %{
          prompt: message,
          codebase_path: codebase_path,
          image: nil,
          resume_session: session_id,
          volumes: default_volumes(),
          system_prompt: nil,
          env: []
        }

        case state.runner.start(run_opts) do
          {:ok, ref} ->
            new_container = %{container | status: :running}
            new_containers = Map.put(state.containers, container_id, new_container)
            new_refs = Map.put(state.sandbox_refs, container_id, ref)

            broadcast_event(state.pubsub, project_id, {:agent_resumed, container_id})

            {:reply, :ok, %{state | containers: new_containers, sandbox_refs: new_refs}}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  @impl true
  def handle_call({:steer_agent, container_id, message}, _from, state) do
    case Map.get(state.containers, container_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      container ->
        case Map.get(state.sandbox_refs, container_id) do
          nil ->
            {:reply, {:error, :not_running}, state}

          ref ->
            result = state.runner.send_input(ref, message, container.session_id)
            {:reply, result, state}
        end
    end
  end

  # Find the most recent lead container with a session_id for the given project
  defp find_existing_lead_session(state, project_id) do
    state.containers
    |> Map.values()
    |> Enum.filter(fn c ->
      c.type == :lead and c.project_id == project_id and c.session_id != nil
    end)
    |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
    |> List.first()
    |> case do
      nil -> nil
      container -> container.session_id
    end
  end

  # Resume a conversation by spawning a new sandbox with --resume
  defp resume_and_reply(state, container, message) do
    # Stop existing sandbox if running
    case Map.fetch(state.sandbox_refs, container.id) do
      {:ok, ref} -> state.runner.stop(ref)
      :error -> :ok
    end

    run_opts = %{
      prompt: message,
      codebase_path: container.codebase_path,
      image: nil,
      resume_session: container.session_id,
      volumes: default_volumes(),
      env: []
    }

    case state.runner.start(run_opts) do
      {:ok, new_ref} ->
        # Update container with new ref, keep same session_id
        updated = Container.add_message(container, :user, message)
        Store.save_container(container.codebase_path, updated)

        new_state = %{
          state
          | containers: Map.put(state.containers, container.id, updated),
            sandbox_refs: Map.put(state.sandbox_refs, container.id, new_ref)
        }

        {:reply, :ok, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  # Public parsing functions

  @doc """
  Parses NDJSON output from Claude Code, stripping ANSI escape codes.
  """
  @spec parse_ndjson_output(String.t()) :: {:ok, map()} | {:error, term()}
  def parse_ndjson_output(raw) do
    # Strip ANSI escape codes:
    # - CSI sequences: \e[...m (colors, cursor movement)
    # - OSC sequences: \e]...(\a|\e\\) (window titles, etc.)
    cleaned =
      raw
      |> then(&Regex.replace(~r/\e\[[0-9;]*[a-zA-Z]/, &1, ""))
      |> then(&Regex.replace(~r/\e\][^\a\e]*(?:\a|\e\\)/, &1, ""))
      |> String.trim()

    if cleaned == "" do
      {:error, :empty}
    else
      case Jason.decode(cleaned) do
        {:ok, data} -> {:ok, data}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # Private functions

  # Mount .ilyk3k/skills over .claude/skills inside the container only.
  # This overlays orchestrator-managed skills without touching the host's
  # .claude directory, which may contain user-owned content.
  defp build_skill_volumes(_skills, project_path) do
    source_skills = Path.join([project_path, ".ilyk3k", "skills"])

    if File.dir?(source_skills) do
      claude_skills = Path.join([project_path, ".claude", "skills"])
      [{source_skills, claude_skills}]
    else
      []
    end
  end

  @doc """
  Builds the prompt for a worker agent, including fail-fast instructions.
  """
  def build_worker_prompt(opts, context_prompt \\ "") do
    bead_id = Keyword.fetch!(opts, :bead_id)
    bead_title = Keyword.get(opts, :bead_title, "")

    """
    #{context_prompt}You are a worker agent. Your task is to complete bead #{bead_id}: #{bead_title}

    Use the beads CLI to update your progress and mark the bead complete when done.

    ## Missing Tool Protocol

    If a tool or command you need is not available (command not found, module not installed, etc.),
    immediately stop and report the failure. Write to your output file:

    ```json
    {
      "status": "failed",
      "error": "missing_tool",
      "tool": "<the missing tool/command>",
      "context": "<what you were trying to do>"
    }
    ```

    Then exit. The orchestrator will install the missing dependency and retry.
    Do not attempt workarounds - fail fast so the environment can be fixed.
    """
  end

  @doc """
  Appends shared blackboard instructions to an agent's system prompt.
  Called for all worker and lead agents so they know how to use the
  blackboard MCP tools for cross-agent knowledge sharing.
  """
  def append_blackboard_instructions(nil), do: @blackboard_prompt_fragment
  def append_blackboard_instructions(prompt), do: prompt <> @blackboard_prompt_fragment

  defp build_image_builder_prompt(opts) do
    criteria = Keyword.fetch!(opts, :acceptance_criteria)

    """
    You are an image builder agent. Your task is to update the project's Dockerfile.

    Acceptance criteria: #{criteria}

    ## Instructions

    1. Analyze what tools are needed based on the acceptance criteria
    2. Update or create .ilyk3k/Dockerfile (FROM orchestrator-agent)
    3. Write .ilyk3k/manifest.json listing tools with verify commands:
       ```json
       {
         "tools": [
           {"name": "tool-name", "verify": "tool-name --version"}
         ]
       }
       ```
    4. Exit when done

    DO NOT attempt to build or test the image - the orchestrator handles that.
    """
  end

  defp ref_to_id(ref) when is_reference(ref) do
    ref |> :erlang.ref_to_list() |> to_string()
  end

  # Handle PTY messages from sandbox processes (ExPTY callbacks send these)
  @impl true
  def handle_info({:pty_data, ref, data}, state) do
    Logger.info("Received PTY data (#{byte_size(data)} bytes)")

    case find_container_by_ref(state, ref) do
      {:ok, container} ->
        # Get existing buffer for this container and prepend to incoming data
        buffer = Map.get(state.output_buffers, container.id, "")
        full_data = buffer <> data

        # Split by newline - last segment may be incomplete
        segments = String.split(full_data, "\n")

        # All but last are complete lines, last is new buffer
        {complete_lines, [new_buffer]} = Enum.split(segments, -1)

        # Process complete lines and collect state updates
        state =
          Enum.reduce(complete_lines, state, fn line, acc_state ->
            line = String.trim(line)

            if line != "" do
              case parse_ndjson_output(line) do
                {:ok, parsed} ->
                  Logger.info("Sandbox #{container.id} output type: #{parsed["type"]}")

                  broadcast_event(
                    acc_state.pubsub,
                    container.project_id,
                    {:sandbox_output, container.id, parsed}
                  )

                  # Handle special messages that update container state
                  handle_parsed_message(acc_state, container.id, parsed)

                {:error, _reason} ->
                  # Non-JSON output (e.g., ANSI title sequences) - ignore silently
                  acc_state
              end
            else
              acc_state
            end
          end)

        # Update buffer
        new_buffers = Map.put(state.output_buffers, container.id, new_buffer)
        {:noreply, %{state | output_buffers: new_buffers}}

      :error ->
        Logger.warning("Received data from unknown PTY ref")
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:pty_exit, ref, exit_code}, state) do
    case find_container_by_ref(state, ref) do
      {:ok, container} ->
        Logger.info("Sandbox #{container.id} exited with code #{exit_code}")

        # Flush any remaining buffer content
        buffer = Map.get(state.output_buffers, container.id, "")

        if buffer != "" do
          buffer = String.trim(buffer)

          if buffer != "" do
            case parse_ndjson_output(buffer) do
              {:ok, parsed} ->
                Logger.info("Sandbox #{container.id} output type: #{parsed["type"]} (final)")

                broadcast_event(
                  state.pubsub,
                  container.project_id,
                  {:sandbox_output, container.id, parsed}
                )

              {:error, _} ->
                :ok
            end
          end
        end

        # Update container status and clean up refs/buffers
        current_container = Map.fetch!(state.containers, container.id)
        {:ok, terminated} = Container.terminate(current_container, {:exit, exit_code})

        # Persist terminated state
        Store.save_container(terminated.codebase_path, terminated)

        new_containers = Map.put(state.containers, container.id, terminated)
        new_refs = Map.delete(state.sandbox_refs, container.id)
        new_buffers = Map.delete(state.output_buffers, container.id)
        broadcast_event(state.pubsub, container.project_id, {:agent_stopped, container.id})

        {:noreply,
         %{
           state
           | containers: new_containers,
             sandbox_refs: new_refs,
             output_buffers: new_buffers
         }}

      :error ->
        Logger.warning("Unknown PTY exited with code #{exit_code}")
        {:noreply, state}
    end
  end

  @impl true
  def handle_info(msg, state) do
    Logger.warning("#{__MODULE__} received unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end

  defp find_container_by_ref(state, ref) do
    Enum.find_value(state.sandbox_refs, :error, fn {container_id, stored_ref} ->
      if stored_ref == ref do
        {:ok, Map.fetch!(state.containers, container_id)}
      else
        nil
      end
    end)
  end

  defp broadcast_event(nil, _project_id, _event), do: :ok

  defp broadcast_event(pubsub, project_id, event) do
    Phoenix.PubSub.broadcast(pubsub, "sandbox:#{project_id}", event)
  end

  # Handle parsed messages that update container state
  defp handle_parsed_message(state, container_id, %{
         "type" => "system",
         "subtype" => "init",
         "session_id" => session_id
       })
       when is_binary(session_id) do
    case Map.fetch(state.containers, container_id) do
      {:ok, container} ->
        updated = Container.set_session_id(container, session_id)
        new_containers = Map.put(state.containers, container_id, updated)
        # Persist to store
        Store.save_container(container.codebase_path, updated)
        %{state | containers: new_containers}

      :error ->
        state
    end
  end

  # Capture assistant messages for conversation history
  defp handle_parsed_message(state, container_id, %{
         "type" => "assistant",
         "message" => %{"content" => content}
       })
       when is_list(content) do
    # Extract text content from the message
    text =
      content
      |> Enum.filter(&(&1["type"] == "text"))
      |> Enum.map(& &1["text"])
      |> Enum.join("")
      |> String.trim()

    # Only store meaningful responses (not just tool use)
    if String.length(text) > 10 do
      case Map.fetch(state.containers, container_id) do
        {:ok, container} ->
          updated = Container.add_message(container, :assistant, text)
          Store.save_container(container.codebase_path, updated)
          %{state | containers: Map.put(state.containers, container_id, updated)}

        :error ->
          state
      end
    else
      state
    end
  end

  defp handle_parsed_message(state, _container_id, _parsed), do: state

  # Generates an MCP config file that tells Claude Code how to connect to the
  # Blackboard MCP server running on the host. The file is written into the
  # project's .ilyk3k/ directory, which is mounted into the Docker sandbox,
  # so agents can access it via --mcp-config.
  defp generate_mcp_config(codebase_path, project_id) do
    config = %{
      "mcpServers" => %{
        "blackboard" => %{
          "type" => "http",
          "url" => "http://host.docker.internal:#{@blackboard_port}/mcp?project_id=#{project_id}"
        }
      }
    }

    config_dir = Path.join(codebase_path, ".ilyk3k")
    File.mkdir_p!(config_dir)
    config_path = Path.join(config_dir, "mcp-blackboard.json")
    File.write!(config_path, Jason.encode!(config, pretty: true))
    config_path
  end

  # No host bind mounts needed — Docker Desktop rejects bind mounts to paths
  # not in its File Sharing config. Credentials are delivered via a named Docker
  # volume (orchestrator-claude-credentials) mounted at /home/agent/.claude by
  # PortRunner, and seeded from host credentials on startup.
  defp default_volumes, do: []

  @credential_volume "orchestrator-claude-credentials"

  # Seeds the credential Docker volume with the host's Claude credentials.
  # Reads ~/.claude/.credentials.json and writes it into the named volume
  # using a disposable alpine container (no host bind mounts needed).
  # Files are chowned to 1000:1000 (the `agent` user inside sandbox containers).
  defp seed_credential_volume do
    home = System.user_home!()
    creds_file = Path.join([home, ".claude", ".credentials.json"])

    case File.read(creds_file) do
      {:ok, content} ->
        encoded = Base.encode64(content)

        case System.cmd("docker", [
               "run",
               "--rm",
               "-v",
               "#{@credential_volume}:/target",
               "alpine",
               "sh",
               "-c",
               "echo '#{encoded}' | base64 -d > /target/.credentials.json && " <>
                 "chown -R 1000:1000 /target"
             ]) do
          {_, 0} ->
            Logger.info("Seeded credential volume from host credentials")
            :ok

          {output, code} ->
            Logger.warning(
              "Failed to seed credential volume (exit #{code}): #{String.trim(output)}"
            )

            {:error, :seed_failed}
        end

      {:error, reason} ->
        Logger.warning("No host credentials found at #{creds_file}: #{inspect(reason)}")
        :ok
    end
  end
end
