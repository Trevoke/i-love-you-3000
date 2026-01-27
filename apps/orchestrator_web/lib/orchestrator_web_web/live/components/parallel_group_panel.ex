defmodule OrchestratorWebWeb.Components.ParallelGroupPanel do
  @moduledoc """
  Renders a parallel group with its work units organized by node.
  """
  use Phoenix.Component

  alias Orchestrator.ParallelGroup

  attr :group, ParallelGroup, required: true
  attr :expanded, :boolean, default: true
  attr :nodes, :list, required: true

  def render(assigns) do
    stats = ParallelGroup.stats(assigns.group)
    running_count = stats.running

    assigns = assign(assigns,
      stats: stats,
      running_count: running_count
    )

    ~H"""
    <div class="parallel-group border border-gray-600 rounded-lg bg-gray-800 p-3">
      <div class="group-header flex justify-between items-center cursor-pointer"
           phx-click="toggle_group" phx-value-group={@group.id}>
        <div class="flex items-center gap-2">
          <span class="text-lg font-medium text-gray-100"><%= @group.id %></span>
          <span class="text-sm text-gray-400">
            <%= @running_count %>/<%= @group.max_concurrency %> active
          </span>
        </div>
        <div class="flex items-center gap-2">
          <span class="text-sm text-gray-300">
            <%= @stats.completed %>/<%= @stats.total %> done
          </span>
          <%= if @stats.failed > 0 do %>
            <span class="text-red-400 text-sm"><%= @stats.failed %> failed</span>
          <% end %>
        </div>
      </div>

      <%= if @expanded do %>
        <div class="group-nodes mt-3 space-y-2 pl-4 border-l-2 border-gray-600">
          <%= for node <- @nodes do %>
            <.node_row
              node={node}
              units={ParallelGroup.units_at_node(@group, node)}
              group_id={@group.id}
            />
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  defp node_row(assigns) do
    running = Enum.filter(assigns.units, &(&1.status == :running))
    pending = Enum.filter(assigns.units, &(&1.status == :pending))
    failed = Enum.filter(assigns.units, &(&1.status == :failed))

    assigns = assign(assigns, running: running, pending: pending, failed: failed)

    ~H"""
    <div class="node-row">
      <div class="flex items-center gap-2">
        <span class={"w-2 h-2 rounded-full #{node_status_color(@running, @pending)}"} />
        <span class="font-medium text-gray-100"><%= @node %></span>
      </div>

      <div class="pl-6 space-y-1">
        <%= for unit <- @running do %>
          <div class="flex items-center gap-2 text-sm">
            <span class="text-blue-400 animate-pulse">*</span>
            <span phx-click="select_unit"
                  phx-value-group={@group_id}
                  phx-value-unit={unit.id}
                  class="cursor-pointer hover:underline text-gray-200">
              <%= unit.id %>
            </span>
            <span class="text-gray-400">running</span>
          </div>
        <% end %>

        <%= for unit <- @failed do %>
          <div class="flex items-center gap-2 text-sm">
            <span class="text-red-400">X</span>
            <span class="text-gray-200"><%= unit.id %></span>
            <span class="text-red-400">failed</span>
            <button phx-click="retry_unit"
                    phx-value-group={@group_id}
                    phx-value-unit={unit.id}
                    class="text-xs text-blue-400 hover:underline">
              retry
            </button>
          </div>
        <% end %>

        <%= if length(@pending) > 0 do %>
          <div class="text-sm text-gray-400">
            (<%= length(@pending) %> queued)
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp node_status_color(running, _pending) when length(running) > 0, do: "bg-blue-500"
  defp node_status_color(_, pending) when length(pending) > 0, do: "bg-gray-500"
  defp node_status_color(_, _), do: "bg-gray-600"
end
