defmodule OrchestratorTui.SigwinchHandler do
  @moduledoc """
  Handles SIGWINCH signals and forwards them to TermUI.Terminal.

  This is a workaround for term_ui not registering for SIGWINCH signals.
  OTP 28 requires explicit signal registration via :os.set_signal/2 and
  adding a handler to erl_signal_server.
  """

  # GenEvent is deprecated but erl_signal_server requires it
  @compile {:no_warn_undefined, GenEvent}
  @dialyzer {:nowarn_function, install: 0}
  use GenEvent

  require Logger

  @doc """
  Installs the SIGWINCH handler.

  Call this after TermUI.Runtime starts but before you need resize events.
  """
  def install do
    # Enable SIGWINCH handling in OTP
    :os.set_signal(:sigwinch, :handle)

    # Add our handler to the signal server
    :gen_event.add_handler(:erl_signal_server, __MODULE__, [])

    Logger.debug("SIGWINCH handler installed")
    :ok
  rescue
    error ->
      Logger.warning("Failed to install SIGWINCH handler: #{inspect(error)}")
      {:error, error}
  end

  @doc """
  Removes the SIGWINCH handler.
  """
  def uninstall do
    :gen_event.delete_handler(:erl_signal_server, __MODULE__, [])
    :os.set_signal(:sigwinch, :default)
    :ok
  rescue
    _ -> :ok
  end

  # GenEvent callbacks

  @impl true
  def init(_args) do
    {:ok, %{}}
  end

  @impl true
  def handle_event(:sigwinch, state) do
    # Forward to TermUI.Terminal GenServer
    # The Terminal GenServer expects :sigwinch atom messages
    case Process.whereis(TermUI.Terminal) do
      nil ->
        Logger.warning("TermUI.Terminal not running, cannot forward SIGWINCH")

      pid ->
        send(pid, :sigwinch)
    end

    {:ok, state}
  end

  # Ignore other signals
  def handle_event(_event, state) do
    {:ok, state}
  end

  @impl true
  def handle_call(_request, state) do
    {:ok, :ok, state}
  end

  @impl true
  def handle_info(_info, state) do
    {:ok, state}
  end

  @impl true
  def terminate(_reason, _state) do
    :ok
  end
end
