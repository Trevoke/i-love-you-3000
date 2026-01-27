defmodule OrchestratorWebWeb.PipelineListLive do
  @moduledoc """
  LiveView showing all design docs and their pipeline runs in an accordion layout.
  This is the main project landing page.
  """
  use OrchestratorWebWeb, :live_view

  alias Orchestrator.ExecutionGraph
  alias Orchestrator.ExecutionGraph.Persistence, as: GraphPersistence

  @impl true
  def mount(%{"project_name" => project_name}, _session, socket) do
    project_path = get_project_path(project_name)

    # Subscribe to events immediately (before loading data)
    if connected?(socket) do
      Phoenix.PubSub.subscribe(OrchestratorWeb.PubSub, "pipeline:#{project_name}")
      # Trigger async data load
      send(self(), {:load_data, project_path})
    end

    {:ok,
     socket
     |> assign(:loading, true)
     |> assign(:project_name, project_name)
     |> assign(:project_path, project_path)
     |> assign(:design_docs, [])
     |> assign(:runs, [])
     |> assign(:expanded, MapSet.new())}
  end

  defp get_project_path(name) do
    base = Application.get_env(:orchestrator_web, :projects_base_path, "~/src/projects")
    Path.expand("#{base}/#{name}")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col">
      <%!-- Header --%>
      <header class="bg-gray-800 border-b border-gray-700 px-6 py-4 flex items-center justify-between">
        <div class="flex items-center gap-4">
          <a href="/" class="text-xl font-bold text-cyan-400">Orchestrator</a>
          <span class="text-gray-500">|</span>
          <span class="text-gray-100">{@project_name}</span>
        </div>
        <div class="flex items-center gap-4">
          <a
            href={"/projects/#{@project_name}/settings"}
            class="px-4 py-2 text-sm rounded-lg bg-gray-700 hover:bg-gray-600 text-gray-300"
          >
            Settings
          </a>
        </div>
      </header>

      <%!-- Loading state --%>
      <div :if={@loading} class="flex-1 flex items-center justify-center">
        <div class="animate-spin h-8 w-8 border-4 border-cyan-400 border-t-transparent rounded-full"></div>
      </div>

      <%!-- Main content --%>
      <main :if={!@loading} class="flex-1 p-6">
        <div class="max-w-4xl mx-auto">
          <h2 class="text-xl font-semibold text-gray-100 mb-4">Design Documents</h2>

          <div :if={@design_docs == []} class="text-gray-400 italic">
            No design documents found. Add files ending in <code>-design.md</code> to <code>docs/plans/</code>
          </div>

          <div class="space-y-2">
            <div :for={doc <- @design_docs} class="bg-gray-800 rounded-lg border border-gray-700">
              <%!-- Section header --%>
              <div class="flex items-center justify-between px-4 py-3 hover:bg-gray-700/50 transition-colors">
                <button
                  phx-click="toggle_section"
                  phx-value-doc={doc}
                  class="flex items-center gap-3 flex-1"
                >
                  <span class={[
                    "transition-transform",
                    if(MapSet.member?(@expanded, doc), do: "rotate-90", else: "")
                  ]}>
                    ▶
                  </span>
                  <span class="font-medium text-gray-100">{Path.basename(doc)}</span>
                  <span class="text-sm text-gray-500">
                    ({length(runs_for_doc(@runs, doc))} runs)
                  </span>
                </button>
                <button
                  phx-click="start_run"
                  phx-value-doc={doc}
                  class="px-3 py-1 text-sm rounded bg-green-600 hover:bg-green-700 text-white"
                >
                  Run
                </button>
              </div>

              <%!-- Expanded section content --%>
              <div
                :if={MapSet.member?(@expanded, doc)}
                class="px-4 pb-3 border-t border-gray-700"
              >
                <div :if={runs_for_doc(@runs, doc) == []} class="py-3 text-gray-400 italic">
                  No runs yet
                </div>
                <div :if={runs_for_doc(@runs, doc) != []} class="divide-y divide-gray-700">
                  <.run_row :for={run <- runs_for_doc(@runs, doc)} run={run} project_name={@project_name} />
                </div>
              </div>
            </div>
          </div>
        </div>
      </main>
    </div>
    """
  end

  defp run_row(assigns) do
    ~H"""
    <a
      href={"/projects/#{@project_name}/runs/#{@run.id}"}
      class="flex items-center gap-4 py-2 hover:bg-gray-700/50 px-2 rounded"
    >
      <span class={["w-2 h-2 rounded-full", status_color(@run)]}></span>
      <span class="font-mono text-sm text-gray-300">{short_id(@run.id)}</span>
      <span class="font-mono text-xs text-gray-500">{short_sha(@run.commit_sha)}</span>
      <span class="text-sm text-gray-400">{relative_time(@run.started_at)}</span>
      <span class="ml-auto text-sm text-gray-500">{progress_text(@run)}</span>
    </a>
    """
  end

  @impl true
  def handle_event("toggle_section", %{"doc" => doc}, socket) do
    expanded = socket.assigns.expanded

    expanded =
      if MapSet.member?(expanded, doc) do
        MapSet.delete(expanded, doc)
      else
        MapSet.put(expanded, doc)
      end

    {:noreply, assign(socket, :expanded, expanded)}
  end

  @impl true
  def handle_event("start_run", %{"doc" => doc}, socket) do
    project_path = socket.assigns.project_path
    project_name = socket.assigns.project_name

    case Orchestrator.PipelineExecutor.start_link(
           project_path: project_path,
           design_doc: doc,
           max_workers: 3,
           supervisor: Orchestrator.SandboxSupervisor,
           pubsub: OrchestratorWeb.PubSub
         ) do
      {:ok, pid} ->
        state = Orchestrator.PipelineExecutor.get_state(pid)
        run_id = state.graph.id

        {:noreply, push_navigate(socket, to: "/projects/#{project_name}/runs/#{run_id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to start pipeline: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:load_data, project_path}, socket) do
    # Verify project exists
    unless File.dir?(project_path) do
      {:noreply,
       socket
       |> put_flash(:error, "Project directory not found: #{project_path}")
       |> redirect(to: "/")}
    else
      # Add to recent projects
      OrchestratorWeb.RecentProjects.add(project_path)

      # Seed if needed
      unless OrchestratorWeb.Seeder.seeded?(project_path) do
        OrchestratorWeb.Seeder.seed(project_path)
      end

      # Load design docs and runs
      design_docs = GraphPersistence.list_available_designs(project_path)
      runs = GraphPersistence.list_runs(project_path)

      # Sort docs by activity and compute auto-expanded sections
      design_docs = sort_docs_by_activity(design_docs, runs)
      expanded = compute_auto_expanded(design_docs, runs)

      {:noreply,
       socket
       |> assign(:loading, false)
       |> assign(:design_docs, design_docs)
       |> assign(:runs, runs)
       |> assign(:expanded, expanded)}
    end
  end

  @impl true
  def handle_info({:pipeline_event, _run_id, _event}, socket) do
    # Reload runs when pipeline events occur
    runs = GraphPersistence.list_runs(socket.assigns.project_path)
    {:noreply, assign(socket, :runs, runs)}
  end

  @impl true
  def handle_info(_msg, socket), do: {:noreply, socket}

  # Helper functions

  defp runs_for_doc(runs, doc) do
    Enum.filter(runs, fn run -> run.template_source == doc end)
  end

  defp short_id(id) when is_binary(id) do
    # "run-1234567890abcdef" -> "run-12345678"
    case String.split(id, "-", parts: 2) do
      [prefix, rest] -> "#{prefix}-#{String.slice(rest, 0, 8)}"
      _ -> String.slice(id, 0, 12)
    end
  end
  defp short_id(_), do: "-------"

  defp short_sha(nil), do: "-------"
  defp short_sha(sha), do: String.slice(sha, 0, 7)

  defp relative_time(nil), do: "-"
  defp relative_time(%DateTime{} = dt) do
    diff = DateTime.diff(DateTime.utc_now(), dt, :second)

    cond do
      diff < 60 -> "#{diff}s ago"
      diff < 3600 -> "#{div(diff, 60)}m ago"
      diff < 86400 -> "#{div(diff, 3600)}h ago"
      true -> "#{div(diff, 86400)}d ago"
    end
  end

  defp status_color(run) do
    case ExecutionGraph.status(run) do
      :completed -> "bg-green-500"
      :running -> "bg-blue-500"
      :failed -> "bg-red-500"
      :rebuilding -> "bg-yellow-500"
      :pending -> "bg-gray-500"
    end
  end

  defp progress_text(run) do
    status = ExecutionGraph.status(run)
    nodes = Map.values(run.nodes)
    total = length(nodes)
    completed = Enum.count(nodes, fn n -> n.status == :completed end)

    case status do
      :running -> "Running #{completed}/#{total}"
      :completed -> "Completed"
      :failed -> "Failed"
      :rebuilding -> "Rebuilding #{completed}/#{total}"
      :pending -> "Pending"
    end
  end

  defp compute_auto_expanded(docs, runs) do
    now = DateTime.utc_now()
    twenty_four_hours_ago = DateTime.add(now, -86400, :second)

    docs
    |> Enum.filter(fn doc ->
      doc_runs = Enum.filter(runs, &(&1.template_source == doc))

      Enum.any?(doc_runs, fn run ->
        # Running pipeline
        ExecutionGraph.status(run) == :running ||
          # Recent pipeline (started within 24h)
          (run.started_at && DateTime.compare(run.started_at, twenty_four_hours_ago) == :gt)
      end)
    end)
    |> MapSet.new()
  end

  defp sort_docs_by_activity(docs, runs) do
    Enum.sort_by(docs, fn doc ->
      doc_runs = Enum.filter(runs, &(&1.template_source == doc))

      has_running = Enum.any?(doc_runs, &(ExecutionGraph.status(&1) == :running))

      latest_start =
        doc_runs
        |> Enum.map(& &1.started_at)
        |> Enum.reject(&is_nil/1)
        |> Enum.max(DateTime, fn -> ~U[1970-01-01 00:00:00Z] end)

      # Sort: running first (0), then by recency (negative timestamp for desc)
      {if(has_running, do: 0, else: 1), DateTime.to_unix(latest_start) * -1}
    end)
  end
end
