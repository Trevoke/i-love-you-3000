defmodule OrchestratorWebWeb.Helpers.Markdown do
  @moduledoc """
  Helper for rendering markdown content as HTML in templates.
  """

  @doc """
  Renders markdown content as HTML.

  Returns a Phoenix.HTML.safe tuple that can be used directly in templates.
  """
  @spec render(String.t()) :: Phoenix.HTML.safe()
  def render(content) when is_binary(content) do
    content
    |> Earmark.as_html!(compact_output: true)
    |> Phoenix.HTML.raw()
  end

  def render(nil), do: Phoenix.HTML.raw("")
end
