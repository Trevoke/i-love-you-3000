defmodule OrchestratorWebWeb.CoreComponents do
  @moduledoc """
  Core UI components.
  """
  use Phoenix.Component
  alias Phoenix.LiveView.JS

  @doc """
  Renders flash messages with auto-dismiss and close button.
  """
  attr :flash, :map, required: true
  attr :kind, :atom, values: [:info, :error], required: true

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = Phoenix.Flash.get(@flash, @kind)}
      id={"flash-#{@kind}"}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "#flash-#{@kind}")}
      phx-hook="AutoDismissFlash"
      data-kind={@kind}
      class={[
        "fixed top-4 right-4 z-50 p-4 pr-10 rounded-lg shadow-lg cursor-pointer",
        @kind == :info && "bg-blue-600 text-white",
        @kind == :error && "bg-red-600 text-white"
      ]}
    >
      {msg}
      <button
        type="button"
        class="absolute top-2 right-2 text-white/80 hover:text-white"
        aria-label="Close"
      >
        ✕
      </button>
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
