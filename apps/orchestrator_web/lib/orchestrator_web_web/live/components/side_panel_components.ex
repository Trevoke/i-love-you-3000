defmodule OrchestratorWebWeb.Components.SidePanelComponents do
  @moduledoc """
  Shared function components for slide-out side panels.

  Provides `panel_shell`, `message_list`, `message_bubble`, and `thinking_indicator`
  as building blocks used by both ChatPanel and AgentDetailPanel.
  """

  use Phoenix.Component

  alias OrchestratorWebWeb.Helpers.Markdown

  @doc """
  Slide-out panel container with optional resize support.

  ## Attributes

    * `id` - DOM element id (required)
    * `visible` - whether the panel is shown
    * `resizable` - adds ResizablePanel hook and drag handle
    * `storage_key` - localStorage key for persisting width
    * `close_event` - event name for the close button
    * `close_target` - phx-target for the close button

  ## Slots

    * `:header` - panel header content
    * `:inner_block` - main panel body
    * `:footer` - panel footer content
  """
  attr :id, :string, required: true
  attr :visible, :boolean, default: false
  attr :resizable, :boolean, default: false
  attr :storage_key, :string, default: nil
  attr :close_event, :string, default: "close"
  attr :close_target, :any, default: nil

  slot :header
  slot :inner_block, required: true
  slot :footer

  def panel_shell(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook={if @resizable, do: "ResizablePanel"}
      data-storage-key={@storage_key}
      data-min-width={if @resizable, do: "300"}
      data-max-width={if @resizable, do: "800"}
      class={[
        "fixed inset-y-0 right-0 w-96 bg-gray-800 border-l border-gray-700 shadow-xl flex flex-col z-40",
        "transition-transform duration-200",
        not @visible && "translate-x-full"
      ]}
    >
      <%= if @resizable do %>
        <div
          data-resize-handle
          class="absolute left-0 top-0 bottom-0 w-1 cursor-ew-resize hover:bg-blue-500 transition-colors"
        />
      <% end %>

      <div class="px-4 py-3 border-b border-gray-700 flex items-center justify-between">
        <div>
          {render_slot(@header)}
        </div>
        <button
          phx-click={@close_event}
          phx-target={@close_target}
          class="text-gray-400 hover:text-gray-200"
        >
          ✕
        </button>
      </div>

      {render_slot(@inner_block)}

      <%= if @footer != [] do %>
        {render_slot(@footer)}
      <% end %>
    </div>
    """
  end

  @doc """
  Scrollable message container with optional auto-scroll.

  ## Attributes

    * `id` - DOM element id (required)
    * `messages` - list of message maps with `:role`, `:content`, `:time`
    * `auto_scroll` - adds ChatAutoScroll hook
    * `role_labels` - map of role atoms to display labels, defaults to user/assistant labels

  ## Slots

    * `:before_messages` - content before the message list (e.g., resume banner)
    * `:after_messages` - content after the message list (e.g., thinking indicator)
  """
  attr :id, :string, required: true
  attr :messages, :list, default: []
  attr :auto_scroll, :boolean, default: false
  attr :role_labels, :map, default: %{user: "You", assistant: "Agent", lead: "Lead"}

  slot :before_messages
  slot :after_messages

  def message_list(assigns) do
    ~H"""
    <div
      class="flex-1 p-4 overflow-y-auto space-y-3"
      id={@id}
      phx-hook={if @auto_scroll, do: "ChatAutoScroll"}
    >
      {render_slot(@before_messages)}

      <div :if={@messages == [] and @before_messages == []} class="text-gray-400 italic text-center py-8">
        No messages yet
      </div>

      <.message_bubble :for={msg <- @messages} message={msg} role_labels={@role_labels} />

      {render_slot(@after_messages)}
    </div>
    """
  end

  @doc """
  Single message bubble with role-based styling.

  ## Attributes

    * `message` - map with `:role`, `:content`, `:time`
    * `role_labels` - map of role atoms to display labels
  """
  attr :message, :map, required: true
  attr :role_labels, :map, default: %{user: "You", assistant: "Agent", lead: "Lead"}

  def message_bubble(assigns) do
    ~H"""
    <div class={[
      "rounded-lg p-3 max-w-[85%]",
      @message.role == :user && "bg-blue-600 ml-auto",
      @message.role in [:assistant, :lead] && "bg-gray-700",
      @message.role == :system && "bg-gray-900 text-gray-400 text-sm text-center mx-auto"
    ]}>
      <div class="text-sm text-gray-400 mb-1">
        {Map.get(@role_labels, @message.role, to_string(@message.role))} · {@message.time}
      </div>
      <div class="text-gray-100 prose-chat">{Markdown.render(@message.content)}</div>
    </div>
    """
  end

  @doc """
  Animated thinking indicator. Renders nothing when status is nil.

  ## Attributes

    * `status` - text to show (e.g., "Using Bash..."), or nil to hide
  """
  attr :status, :string, default: nil

  def thinking_indicator(assigns) do
    ~H"""
    <div :if={@status} class="rounded-lg p-3 max-w-[85%] bg-gray-700 border border-gray-600">
      <div class="flex items-center gap-2 text-gray-300">
        <span class="inline-block animate-spin">⟳</span>
        <span>{@status}</span>
      </div>
    </div>
    """
  end
end
