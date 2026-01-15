defmodule OrchestratorWebWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  Note: This is a stub module. Full implementation comes in Task 1.5.
  """
  use Phoenix.Component

  @doc """
  Renders flash messages.

  Note: Stub implementation - will be replaced in Task 1.5.
  """
  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <!-- Flash messages placeholder - implemented in Task 1.5 -->
    """
  end
end
