defmodule Orchestrator.NdjsonParser do
  @moduledoc """
  Parses newline-delimited JSON (NDJSON) output from Claude Code containers.
  """

  @type message_type :: :system | :assistant | :user | :result | :stream_event | :unknown

  @doc """
  Parses a single line of NDJSON.
  """
  @spec parse_line(String.t()) :: {:ok, map() | :empty} | {:error, term()}
  def parse_line(line) do
    trimmed = String.trim(line)

    if trimmed == "" do
      {:ok, :empty}
    else
      Jason.decode(trimmed)
    end
  end

  @doc """
  Extracts the message type from a parsed message.
  """
  @spec message_type(map()) :: message_type()
  def message_type(%{"type" => "system"}), do: :system
  def message_type(%{"type" => "assistant"}), do: :assistant
  def message_type(%{"type" => "user"}), do: :user
  def message_type(%{"type" => "result"}), do: :result
  def message_type(%{"type" => "stream_event"}), do: :stream_event
  def message_type(_), do: :unknown

  @doc """
  Returns true if this message signals completion.
  """
  @spec is_completion?(map()) :: boolean()
  def is_completion?(%{"type" => "result"}), do: true
  def is_completion?(_), do: false
end
