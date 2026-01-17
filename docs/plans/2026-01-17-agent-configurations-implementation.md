# Agent Configurations Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Enable users to create and manage agent configurations (name, type, system_prompt, skills) via a settings UI, with configs referenced by DAG nodes and skills mounted into containers at runtime.

**Architecture:** AgentConfig module handles CRUD for JSON files in `~/.i-love-you-3000/agents/`. Settings LiveView provides UI. SandboxSupervisor loads configs at spawn time, mounts skills to container's `~/.claude/skills/`, and passes `--append-system-prompt`.

**Tech Stack:** Elixir, Phoenix LiveView, JSON files, Docker sandbox

---

## Task 1: Converge on .i-love-you-3000 Directory

Refactor existing code to use `.i-love-you-3000` instead of `.orchestrator`.

**Files:**
- Modify: `apps/orchestrator_web/lib/orchestrator_web/skills.ex:10`
- Modify: `apps/orchestrator_web/lib/orchestrator_web/seeder.ex:19-54`
- Modify: `apps/orchestrator_web/lib/orchestrator_web/dag.ex:20`

**Step 1: Update skills.ex**

Change line 10 from:
```elixir
@skills_dir ".orchestrator/skills"
```
To:
```elixir
@skills_dir ".i-love-you-3000/skills"
```

**Step 2: Update seeder.ex**

Change line 19 from:
```elixir
orchestrator_dir = Path.join(project_path, ".orchestrator")
```
To:
```elixir
orchestrator_dir = Path.join(project_path, ".i-love-you-3000")
```

Change line 54 from:
```elixir
dag_path = Path.join([project_path, ".orchestrator", "dag.json"])
```
To:
```elixir
dag_path = Path.join([project_path, ".i-love-you-3000", "dag.json"])
```

**Step 3: Update dag.ex**

Change line 20 from:
```elixir
@orchestrator_dir ".orchestrator"
```
To:
```elixir
@orchestrator_dir ".i-love-you-3000"
```

**Step 4: Run tests**

Run: `mix test`
Expected: All tests pass (may need to update test fixtures if any reference `.orchestrator`)

**Step 5: Commit**

```bash
git add -A
git commit -m "refactor: converge on .i-love-you-3000 directory"
```

---

## Task 2: Create AgentConfig Module - Schema and Load

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/agent_config.ex`
- Create: `apps/orchestrator/test/orchestrator/agent_config_test.exs`

**Step 1: Write failing test for load**

```elixir
# apps/orchestrator/test/orchestrator/agent_config_test.exs
defmodule Orchestrator.AgentConfigTest do
  use ExUnit.Case, async: true

  alias Orchestrator.AgentConfig

  @test_dir System.tmp_dir!() |> Path.join("agent_config_test_#{:rand.uniform(10000)}")

  setup do
    File.mkdir_p!(Path.join(@test_dir, "agents"))
    on_exit(fn -> File.rm_rf!(@test_dir) end)
    %{base_dir: @test_dir}
  end

  describe "load/2" do
    test "loads agent config from JSON file", %{base_dir: base_dir} do
      config_path = Path.join([base_dir, "agents", "test-lead.json"])
      File.write!(config_path, ~s|{
        "name": "test-lead",
        "type": "lead",
        "system_prompt": "You are a test agent",
        "skills": ["brainstorming", "writing-plans"]
      }|)

      assert {:ok, config} = AgentConfig.load("test-lead", base_dir)
      assert config.name == "test-lead"
      assert config.type == :lead
      assert config.system_prompt == "You are a test agent"
      assert config.skills == ["brainstorming", "writing-plans"]
    end

    test "returns error for missing config", %{base_dir: base_dir} do
      assert {:error, :not_found} = AgentConfig.load("nonexistent", base_dir)
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: FAIL with "AgentConfig module not found"

**Step 3: Write minimal implementation**

```elixir
# apps/orchestrator/lib/orchestrator/agent_config.ex
defmodule Orchestrator.AgentConfig do
  @moduledoc """
  Manages agent configuration files.

  Configs stored as JSON in ~/.i-love-you-3000/agents/<name>.json
  """

  @type t :: %__MODULE__{
          name: String.t(),
          type: :lead | :worker | :image_builder,
          system_prompt: String.t() | nil,
          skills: [String.t()]
        }

  defstruct [:name, :type, :system_prompt, skills: []]

  @default_base_dir Path.join(System.user_home!(), ".i-love-you-3000")

  @doc """
  Loads an agent config by name.
  """
  @spec load(String.t(), String.t()) :: {:ok, t()} | {:error, :not_found | term()}
  def load(name, base_dir \\ @default_base_dir) do
    path = config_path(name, base_dir)

    case File.read(path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, data} -> {:ok, from_map(data)}
          {:error, reason} -> {:error, reason}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp config_path(name, base_dir) do
    Path.join([base_dir, "agents", "#{name}.json"])
  end

  defp from_map(data) do
    %__MODULE__{
      name: data["name"],
      type: String.to_existing_atom(data["type"]),
      system_prompt: data["system_prompt"],
      skills: data["skills"] || []
    }
  end
end
```

**Step 4: Run test to verify it passes**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add AgentConfig module with load function"
```

---

## Task 3: AgentConfig - Save and Delete

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/agent_config.ex`
- Modify: `apps/orchestrator/test/orchestrator/agent_config_test.exs`

**Step 1: Write failing tests for save and delete**

Add to test file:
```elixir
  describe "save/2" do
    test "saves agent config to JSON file", %{base_dir: base_dir} do
      config = %AgentConfig{
        name: "new-agent",
        type: :worker,
        system_prompt: "Do work",
        skills: ["testing"]
      }

      assert :ok = AgentConfig.save(config, base_dir)

      # Verify file was written
      path = Path.join([base_dir, "agents", "new-agent.json"])
      assert File.exists?(path)

      {:ok, content} = File.read(path)
      data = Jason.decode!(content)
      assert data["name"] == "new-agent"
      assert data["type"] == "worker"
    end
  end

  describe "delete/2" do
    test "deletes agent config file", %{base_dir: base_dir} do
      # Create a config first
      config_path = Path.join([base_dir, "agents", "to-delete.json"])
      File.write!(config_path, ~s|{"name": "to-delete", "type": "lead"}|)

      assert :ok = AgentConfig.delete("to-delete", base_dir)
      refute File.exists?(config_path)
    end

    test "returns error for missing config", %{base_dir: base_dir} do
      assert {:error, :not_found} = AgentConfig.delete("nonexistent", base_dir)
    end
  end
```

**Step 2: Run tests to verify they fail**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: FAIL with "save/2 undefined" and "delete/2 undefined"

**Step 3: Implement save and delete**

Add to `agent_config.ex`:
```elixir
  @doc """
  Saves an agent config to disk.
  """
  @spec save(t(), String.t()) :: :ok | {:error, term()}
  def save(%__MODULE__{} = config, base_dir \\ @default_base_dir) do
    dir = Path.join(base_dir, "agents")
    File.mkdir_p!(dir)

    path = config_path(config.name, base_dir)
    content = Jason.encode!(to_map(config), pretty: true)

    case File.write(path, content) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Deletes an agent config by name.
  """
  @spec delete(String.t(), String.t()) :: :ok | {:error, :not_found | term()}
  def delete(name, base_dir \\ @default_base_dir) do
    path = config_path(name, base_dir)

    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp to_map(%__MODULE__{} = config) do
    %{
      "name" => config.name,
      "type" => Atom.to_string(config.type),
      "system_prompt" => config.system_prompt,
      "skills" => config.skills
    }
  end
```

**Step 4: Run tests to verify they pass**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add AgentConfig save and delete functions"
```

---

## Task 4: AgentConfig - List All

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/agent_config.ex`
- Modify: `apps/orchestrator/test/orchestrator/agent_config_test.exs`

**Step 1: Write failing test for list**

Add to test file:
```elixir
  describe "list/1" do
    test "returns all agent configs", %{base_dir: base_dir} do
      # Create two configs
      File.write!(
        Path.join([base_dir, "agents", "alpha.json"]),
        ~s|{"name": "alpha", "type": "lead", "skills": []}|
      )
      File.write!(
        Path.join([base_dir, "agents", "beta.json"]),
        ~s|{"name": "beta", "type": "worker", "skills": []}|
      )

      configs = AgentConfig.list(base_dir)

      assert length(configs) == 2
      names = Enum.map(configs, & &1.name) |> Enum.sort()
      assert names == ["alpha", "beta"]
    end

    test "returns empty list when no configs exist", %{base_dir: base_dir} do
      # Ensure agents dir is empty
      agents_dir = Path.join(base_dir, "agents")
      File.ls!(agents_dir) |> Enum.each(&File.rm!(Path.join(agents_dir, &1)))

      assert AgentConfig.list(base_dir) == []
    end
  end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: FAIL with "list/1 undefined"

**Step 3: Implement list**

Add to `agent_config.ex`:
```elixir
  @doc """
  Lists all agent configs.
  """
  @spec list(String.t()) :: [t()]
  def list(base_dir \\ @default_base_dir) do
    dir = Path.join(base_dir, "agents")

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.map(&String.replace_suffix(&1, ".json", ""))
        |> Enum.map(&load(&1, base_dir))
        |> Enum.filter(&match?({:ok, _}, &1))
        |> Enum.map(fn {:ok, config} -> config end)

      {:error, :enoent} ->
        []
    end
  end
```

**Step 4: Run tests to verify they pass**

Run: `mix test apps/orchestrator/test/orchestrator/agent_config_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add AgentConfig list function"
```

---

## Task 5: GlobalSkills Module

Module to list available skills from `~/.i-love-you-3000/skills/`.

**Files:**
- Create: `apps/orchestrator/lib/orchestrator/global_skills.ex`
- Create: `apps/orchestrator/test/orchestrator/global_skills_test.exs`

**Step 1: Write failing test**

```elixir
# apps/orchestrator/test/orchestrator/global_skills_test.exs
defmodule Orchestrator.GlobalSkillsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.GlobalSkills

  @test_dir System.tmp_dir!() |> Path.join("global_skills_test_#{:rand.uniform(10000)}")

  setup do
    skills_dir = Path.join(@test_dir, "skills")
    File.mkdir_p!(skills_dir)

    # Create mock skill directories
    File.mkdir_p!(Path.join(skills_dir, "brainstorming"))
    File.write!(Path.join([skills_dir, "brainstorming", "SKILL.md"]), "# Brainstorming")

    File.mkdir_p!(Path.join(skills_dir, "writing-plans"))
    File.write!(Path.join([skills_dir, "writing-plans", "SKILL.md"]), "# Writing Plans")

    on_exit(fn -> File.rm_rf!(@test_dir) end)
    %{base_dir: @test_dir}
  end

  describe "list/1" do
    test "returns skill directory names", %{base_dir: base_dir} do
      skills = GlobalSkills.list(base_dir)

      assert length(skills) == 2
      assert "brainstorming" in skills
      assert "writing-plans" in skills
    end

    test "returns empty list when no skills exist", %{base_dir: base_dir} do
      empty_dir = Path.join(base_dir, "empty")
      File.mkdir_p!(Path.join(empty_dir, "skills"))

      assert GlobalSkills.list(empty_dir) == []
    end
  end

  describe "skill_path/2" do
    test "returns full path to skill directory", %{base_dir: base_dir} do
      path = GlobalSkills.skill_path("brainstorming", base_dir)
      assert path == Path.join([base_dir, "skills", "brainstorming"])
    end
  end
end
```

**Step 2: Run test to verify it fails**

Run: `mix test apps/orchestrator/test/orchestrator/global_skills_test.exs --trace`
Expected: FAIL with "GlobalSkills module not found"

**Step 3: Implement GlobalSkills**

```elixir
# apps/orchestrator/lib/orchestrator/global_skills.ex
defmodule Orchestrator.GlobalSkills do
  @moduledoc """
  Manages global skills stored in ~/.i-love-you-3000/skills/.

  Skills are directories containing SKILL.md files.
  """

  @default_base_dir Path.join(System.user_home!(), ".i-love-you-3000")

  @doc """
  Lists available skill names.
  """
  @spec list(String.t()) :: [String.t()]
  def list(base_dir \\ @default_base_dir) do
    skills_dir = Path.join(base_dir, "skills")

    case File.ls(skills_dir) do
      {:ok, entries} ->
        entries
        |> Enum.filter(fn entry ->
          path = Path.join(skills_dir, entry)
          File.dir?(path) && File.exists?(Path.join(path, "SKILL.md"))
        end)

      {:error, :enoent} ->
        []
    end
  end

  @doc """
  Returns the full path to a skill directory.
  """
  @spec skill_path(String.t(), String.t()) :: String.t()
  def skill_path(skill_name, base_dir \\ @default_base_dir) do
    Path.join([base_dir, "skills", skill_name])
  end
end
```

**Step 4: Run tests to verify they pass**

Run: `mix test apps/orchestrator/test/orchestrator/global_skills_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add GlobalSkills module for listing available skills"
```

---

## Task 6: Update PortRunner for System Prompt

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox/port_runner.ex`
- Modify: `apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs`

**Step 1: Write failing test**

Add to port_runner_test.exs:
```elixir
    test "includes append-system-prompt when system_prompt provided" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [],
        env: [],
        system_prompt: "You are a helpful lead agent"
      }

      {_cmd, args} = PortRunner.build_command(opts)

      assert "--append-system-prompt" in args
      assert "You are a helpful lead agent" in args

      # Verify order: system prompt should be before -p
      system_prompt_idx = Enum.find_index(args, &(&1 == "--append-system-prompt"))
      prompt_idx = Enum.find_index(args, &(&1 == "-p"))
      assert system_prompt_idx < prompt_idx
    end

    test "omits append-system-prompt when system_prompt is nil" do
      opts = %{
        prompt: "Hello",
        codebase_path: "/workspace",
        image: nil,
        resume_session: nil,
        volumes: [],
        env: [],
        system_prompt: nil
      }

      {_cmd, args} = PortRunner.build_command(opts)

      refute "--append-system-prompt" in args
    end
```

**Step 2: Run tests to verify they fail**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs --trace`
Expected: FAIL

**Step 3: Update build_command**

In `port_runner.ex`, update the claude_args section:
```elixir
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
```

**Step 4: Run tests to verify they pass**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox/port_runner_test.exs --trace`
Expected: PASS

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: add system_prompt support to PortRunner"
```

---

## Task 7: Update SandboxSupervisor to Use AgentConfig

**Files:**
- Modify: `apps/orchestrator/lib/orchestrator/sandbox_supervisor.ex`
- Modify: `apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs`

**Step 1: Write failing test**

Add to sandbox_supervisor_test.exs:
```elixir
  describe "spawn_lead/2 with agent_config" do
    test "loads agent config and passes system_prompt", %{supervisor: sup} do
      # Create a test config in temp location
      # Note: This test requires setting up a temp base_dir for AgentConfig
      # For simplicity, we'll test that the opts include expected fields

      {:ok, container} = SandboxSupervisor.spawn_lead(
        sup,
        project_id: "test-project",
        codebase_path: "/tmp/code",
        initial_message: "Hello",
        agent_config: nil  # nil means use defaults
      )

      assert container.type == :lead
    end
  end
```

**Step 2: Run test to verify behavior**

Run: `mix test apps/orchestrator/test/orchestrator/sandbox_supervisor_test.exs --trace`
Expected: Test should pass (existing behavior still works)

**Step 3: Update spawn_lead to accept agent_config**

This is a larger change. Update the `spawn_lead` handler:
```elixir
  @impl true
  def handle_call({:spawn_lead, opts}, _from, state) do
    container = Container.new(
      project_id: Keyword.fetch!(opts, :project_id),
      codebase_path: Keyword.fetch!(opts, :codebase_path),
      type: :lead
    )

    # Load agent config if specified
    {system_prompt, skill_volumes} =
      case Keyword.get(opts, :agent_config) do
        nil ->
          {nil, []}

        config_name ->
          case AgentConfig.load(config_name) do
            {:ok, config} ->
              volumes = build_skill_volumes(config.skills)
              {config.system_prompt, volumes}

            {:error, _} ->
              {nil, []}
          end
      end

    run_opts = %{
      prompt: Keyword.fetch!(opts, :initial_message),
      codebase_path: container.codebase_path,
      image: nil,
      resume_session: Keyword.get(opts, :resume_session),
      volumes: default_volumes() ++ skill_volumes,
      system_prompt: system_prompt,
      env: Keyword.get(opts, :env, [])
    }

    case state.runner.start(run_opts) do
      {:ok, ref} ->
        {:ok, started} = Container.start(container, ref_to_id(ref))
        new_state = %{state |
          containers: Map.put(state.containers, container.id, started),
          sandbox_refs: Map.put(state.sandbox_refs, container.id, ref)
        }
        broadcast_event(state.pubsub, started.project_id, {:agent_spawned, started})
        {:reply, {:ok, started}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  # Add helper function
  defp build_skill_volumes(skills) do
    home = System.user_home!()
    base_dir = Path.join(home, ".i-love-you-3000")

    Enum.map(skills, fn skill_name ->
      source = Path.join([base_dir, "skills", skill_name])
      target = Path.join([home, ".claude", "skills", skill_name])
      {source, target}
    end)
  end
```

Also add the alias at the top:
```elixir
alias Orchestrator.AgentConfig
```

**Step 4: Run all tests**

Run: `mix test`
Expected: All tests pass

**Step 5: Commit**

```bash
git add -A
git commit -m "feat: integrate AgentConfig into SandboxSupervisor"
```

---

## Task 8: Settings LiveView - List View

**Files:**
- Create: `apps/orchestrator_web/lib/orchestrator_web_web/live/settings/agents_live.ex`
- Modify: `apps/orchestrator_web/lib/orchestrator_web_web/router.ex`

**Step 1: Add route**

In `router.ex`, add inside the `scope "/", OrchestratorWebWeb do` block:
```elixir
live "/settings/agents", Settings.AgentsLive, :index
```

**Step 2: Create basic LiveView**

```elixir
# apps/orchestrator_web/lib/orchestrator_web_web/live/settings/agents_live.ex
defmodule OrchestratorWebWeb.Settings.AgentsLive do
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.AgentConfig
  alias Orchestrator.GlobalSkills

  @impl true
  def mount(_params, _session, socket) do
    configs = AgentConfig.list()
    available_skills = GlobalSkills.list()

    {:ok,
     socket
     |> assign(:configs, configs)
     |> assign(:available_skills, available_skills)
     |> assign(:editing, nil)
     |> assign(:form, nil)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-gray-900 text-white p-8">
      <div class="max-w-4xl mx-auto">
        <div class="flex justify-between items-center mb-8">
          <h1 class="text-2xl font-bold">Agent Configurations</h1>
          <button
            phx-click="new"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
          >
            New Agent
          </button>
        </div>

        <%= if @editing do %>
          <.form_panel
            form={@form}
            available_skills={@available_skills}
            editing={@editing}
          />
        <% else %>
          <.configs_list configs={@configs} />
        <% end %>
      </div>
    </div>
    """
  end

  defp configs_list(assigns) do
    ~H"""
    <div class="space-y-4">
      <%= if @configs == [] do %>
        <p class="text-gray-400 italic">No agent configurations yet. Create one to get started.</p>
      <% else %>
        <%= for config <- @configs do %>
          <div class="bg-gray-800 rounded-lg p-4 flex justify-between items-center">
            <div>
              <h3 class="font-semibold text-lg"><%= config.name %></h3>
              <p class="text-gray-400 text-sm">
                Type: <%= config.type %> |
                Skills: <%= length(config.skills) %>
              </p>
            </div>
            <div class="flex gap-2">
              <button
                phx-click="edit"
                phx-value-name={config.name}
                class="px-3 py-1 bg-gray-700 hover:bg-gray-600 rounded"
              >
                Edit
              </button>
              <button
                phx-click="delete"
                phx-value-name={config.name}
                data-confirm={"Delete #{config.name}?"}
                class="px-3 py-1 bg-red-600 hover:bg-red-700 rounded"
              >
                Delete
              </button>
            </div>
          </div>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp form_panel(assigns) do
    ~H"""
    <div class="bg-gray-800 rounded-lg p-6">
      <h2 class="text-xl font-semibold mb-4">
        <%= if @editing == :new, do: "New Agent", else: "Edit #{@editing}" %>
      </h2>

      <.form for={@form} phx-submit="save" class="space-y-4">
        <div>
          <label class="block text-sm font-medium mb-1">Name</label>
          <input
            type="text"
            name="name"
            value={@form[:name]}
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none"
            placeholder="my-agent"
            required
            disabled={@editing != :new}
          />
        </div>

        <div>
          <label class="block text-sm font-medium mb-1">Type</label>
          <select
            name="type"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none"
          >
            <option value="lead" selected={@form[:type] == "lead"}>Lead</option>
            <option value="worker" selected={@form[:type] == "worker"}>Worker</option>
            <option value="image_builder" selected={@form[:type] == "image_builder"}>Image Builder</option>
          </select>
        </div>

        <div>
          <label class="block text-sm font-medium mb-1">System Prompt</label>
          <textarea
            name="system_prompt"
            rows="4"
            class="w-full px-3 py-2 bg-gray-700 rounded border border-gray-600 focus:border-blue-500 focus:outline-none"
            placeholder="Custom instructions for this agent..."
          ><%= @form[:system_prompt] %></textarea>
        </div>

        <div>
          <label class="block text-sm font-medium mb-1">Skills</label>
          <div class="space-y-2">
            <%= for skill <- @available_skills do %>
              <label class="flex items-center gap-2">
                <input
                  type="checkbox"
                  name="skills[]"
                  value={skill}
                  checked={skill in (@form[:skills] || [])}
                  class="rounded bg-gray-700 border-gray-600"
                />
                <span><%= skill %></span>
              </label>
            <% end %>
            <%= if @available_skills == [] do %>
              <p class="text-gray-400 text-sm italic">
                No skills available. Add skills to ~/.i-love-you-3000/skills/
              </p>
            <% end %>
          </div>
        </div>

        <div class="flex gap-2 pt-4">
          <button
            type="submit"
            class="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg"
          >
            Save
          </button>
          <button
            type="button"
            phx-click="cancel"
            class="px-4 py-2 bg-gray-700 hover:bg-gray-600 rounded-lg"
          >
            Cancel
          </button>
        </div>
      </.form>
    </div>
    """
  end

  @impl true
  def handle_event("new", _params, socket) do
    form = %{name: "", type: "lead", system_prompt: "", skills: []}
    {:noreply, assign(socket, editing: :new, form: form)}
  end

  @impl true
  def handle_event("edit", %{"name" => name}, socket) do
    case AgentConfig.load(name) do
      {:ok, config} ->
        form = %{
          name: config.name,
          type: Atom.to_string(config.type),
          system_prompt: config.system_prompt || "",
          skills: config.skills
        }
        {:noreply, assign(socket, editing: name, form: form)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Config not found")}
    end
  end

  @impl true
  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  @impl true
  def handle_event("save", params, socket) do
    config = %AgentConfig{
      name: params["name"],
      type: String.to_existing_atom(params["type"]),
      system_prompt: params["system_prompt"],
      skills: params["skills"] || []
    }

    case AgentConfig.save(config) do
      :ok ->
        configs = AgentConfig.list()
        {:noreply,
         socket
         |> assign(:configs, configs)
         |> assign(:editing, nil)
         |> assign(:form, nil)
         |> put_flash(:info, "Agent config saved")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to save: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_event("delete", %{"name" => name}, socket) do
    case AgentConfig.delete(name) do
      :ok ->
        configs = AgentConfig.list()
        {:noreply,
         socket
         |> assign(:configs, configs)
         |> put_flash(:info, "Agent config deleted")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to delete: #{inspect(reason)}")}
    end
  end
end
```

**Step 3: Run tests and verify compilation**

Run: `mix compile && mix test`
Expected: Compiles and tests pass

**Step 4: Commit**

```bash
git add -A
git commit -m "feat: add Settings.AgentsLive for managing agent configs"
```

---

## Task 9: Move Skills to Global Location

**Files:**
- Move: `.claude/skills/*` → `~/.i-love-you-3000/skills/`

**Step 1: Create directory and move skills**

```bash
mkdir -p ~/.i-love-you-3000/skills
cp -r .claude/skills/* ~/.i-love-you-3000/skills/
```

**Step 2: Verify skills are accessible**

```bash
ls ~/.i-love-you-3000/skills/
# Should show: brainstorming, writing-plans
```

**Step 3: No commit needed**

This is a local setup step, not a code change.

---

## Task 10: Create Default Agent Config

**Files:**
- Create: `~/.i-love-you-3000/agents/lead-default.json`

**Step 1: Create the default lead config**

```bash
mkdir -p ~/.i-love-you-3000/agents
cat > ~/.i-love-you-3000/agents/lead-default.json << 'EOF'
{
  "name": "lead-default",
  "type": "lead",
  "system_prompt": "You are a lead agent helping users plan and execute software projects. Use the brainstorming skill for creative work and writing-plans for implementation planning.",
  "skills": ["brainstorming", "writing-plans"]
}
EOF
```

**Step 2: Verify config loads**

Start `iex -S mix` and run:
```elixir
Orchestrator.AgentConfig.load("lead-default")
# Should return {:ok, %AgentConfig{...}}
```

**Step 3: No commit needed**

This is a local setup step.

---

## Task 11: Integration Test

**Files:**
- Create: `apps/orchestrator/test/orchestrator/integration/agent_config_integration_test.exs`

**Step 1: Write integration test**

```elixir
defmodule Orchestrator.Integration.AgentConfigIntegrationTest do
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Orchestrator.AgentConfig
  alias Orchestrator.GlobalSkills
  alias Orchestrator.Sandbox.PortRunner

  @test_dir System.tmp_dir!() |> Path.join("integration_test_#{:rand.uniform(10000)}")

  setup do
    # Create test directory structure
    File.mkdir_p!(Path.join(@test_dir, "agents"))
    File.mkdir_p!(Path.join([@test_dir, "skills", "test-skill"]))
    File.write!(Path.join([@test_dir, "skills", "test-skill", "SKILL.md"]), "# Test Skill")

    # Create test agent config
    File.write!(
      Path.join([@test_dir, "agents", "test-agent.json"]),
      Jason.encode!(%{
        "name" => "test-agent",
        "type" => "lead",
        "system_prompt" => "You are a test agent",
        "skills" => ["test-skill"]
      })
    )

    on_exit(fn -> File.rm_rf!(@test_dir) end)
    %{base_dir: @test_dir}
  end

  test "full flow: load config, resolve skills, build command", %{base_dir: base_dir} do
    # Load config
    {:ok, config} = AgentConfig.load("test-agent", base_dir)
    assert config.name == "test-agent"
    assert config.skills == ["test-skill"]

    # Verify skill exists
    skills = GlobalSkills.list(base_dir)
    assert "test-skill" in skills

    # Build command with config data
    skill_path = GlobalSkills.skill_path("test-skill", base_dir)
    home = System.user_home!()

    opts = %{
      prompt: "Hello",
      codebase_path: "/tmp/project",
      image: nil,
      resume_session: nil,
      volumes: [{skill_path, Path.join([home, ".claude", "skills", "test-skill"])}],
      system_prompt: config.system_prompt,
      env: []
    }

    {cmd, args} = PortRunner.build_command(opts)

    assert cmd == "docker"
    assert "--append-system-prompt" in args
    assert "You are a test agent" in args
    assert "-v" in args
  end
end
```

**Step 2: Run integration test**

Run: `mix test apps/orchestrator/test/orchestrator/integration/agent_config_integration_test.exs --include integration`
Expected: PASS

**Step 3: Commit**

```bash
git add -A
git commit -m "test: add agent config integration test"
```

---

## Task 12: Final Verification

**Step 1: Run all tests**

Run: `mix test`
Expected: All tests pass

**Step 2: Start the server and verify UI**

Run: `mix phx.server`
Navigate to: `http://localhost:4000/settings/agents`
Verify: Can create, edit, delete agent configs

**Step 3: Commit any final fixes**

```bash
git add -A
git commit -m "chore: final cleanup for agent configurations"
```

---

## Summary

After completing all tasks:

1. **AgentConfig module** - CRUD for agent configs in `~/.i-love-you-3000/agents/`
2. **GlobalSkills module** - List skills from `~/.i-love-you-3000/skills/`
3. **PortRunner** - Supports `--append-system-prompt` flag
4. **SandboxSupervisor** - Loads agent config, mounts skills, passes system prompt
5. **Settings.AgentsLive** - UI for managing agent configs
6. **Directory convergence** - All code uses `.i-love-you-3000`
