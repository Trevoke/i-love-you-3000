defmodule OrchestratorWebWeb.CoreComponents do
  @moduledoc """
  Core UI components.
  """
  use Phoenix.Component

  @doc """
  Renders flash messages.
  """
  attr :flash, :map, required: true
  attr :kind, :atom, values: [:info, :error], required: true

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = Phoenix.Flash.get(@flash, @kind)}
      class={[
        "fixed top-4 right-4 z-50 p-4 rounded-lg shadow-lg",
        @kind == :info && "bg-blue-600 text-white",
        @kind == :error && "bg-red-600 text-white"
      ]}
    >
      {msg}
    </div>
    """
  end

  @doc """
  Renders a group of flash messages.
  """
  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <.flash flash={@flash} kind={:info} />
    <.flash flash={@flash} kind={:error} />
    """
  end

  @doc """
  Renders a button.
  """
  attr :type, :string, default: "button"
  attr :class, :string, default: ""
  attr :rest, :global
  slot :inner_block, required: true

  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[
        "px-4 py-2 rounded-lg font-medium transition-colors",
        "bg-blue-600 hover:bg-blue-700 text-white",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  Renders a panel/card.
  """
  attr :title, :string, default: nil
  attr :class, :string, default: ""
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <div class={["bg-gray-800 rounded-lg border border-gray-700", @class]}>
      <div :if={@title} class="px-4 py-3 border-b border-gray-700">
        <h3 class="font-semibold text-gray-100">{@title}</h3>
      </div>
      <div class="p-4">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
