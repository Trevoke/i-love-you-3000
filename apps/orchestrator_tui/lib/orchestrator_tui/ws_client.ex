defmodule OrchestratorTui.WsClient do
  @moduledoc """
  WebSocket client for connecting TUI to Phoenix channels.
  """

  defmodule Message do
    @moduledoc false
    defstruct [:topic, :event, :payload, :ref]
  end

  @default_host "localhost"
  @default_port 4002

  @doc """
  Builds WebSocket URL from options.
  """
  @spec build_url(keyword()) :: String.t()
  def build_url(opts) do
    host = Keyword.get(opts, :host, @default_host)
    port = Keyword.get(opts, :port, @default_port)
    project_id = Keyword.fetch!(opts, :project_id)

    "ws://#{host}:#{port}/socket/websocket?project_id=#{project_id}"
  end

  @doc """
  Encodes a message for Phoenix channels.
  """
  @spec encode_message(String.t(), String.t(), map()) :: String.t()
  def encode_message(topic, event, payload) do
    Jason.encode!(%{
      "topic" => topic,
      "event" => event,
      "payload" => payload,
      "ref" => generate_ref()
    })
  end

  @doc """
  Encodes a join message for a channel.
  """
  @spec encode_join(String.t()) :: String.t()
  def encode_join(topic) do
    encode_message(topic, "phx_join", %{})
  end

  @doc """
  Decodes a Phoenix channel message.
  """
  @spec decode_message(String.t()) :: {:ok, Message.t()} | {:error, term()}
  def decode_message(raw) do
    case Jason.decode(raw) do
      {:ok, %{"topic" => topic, "event" => event, "payload" => payload} = data} ->
        {:ok,
         %Message{
           topic: topic,
           event: event,
           payload: payload,
           ref: data["ref"]
         }}

      {:ok, _} ->
        {:error, :invalid_format}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp generate_ref do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end
end
