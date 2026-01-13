defmodule Orchestrator.Docker.Client do
  @moduledoc """
  Behaviour for Docker client implementations.
  """

  @type container_opts :: %{
          image: String.t(),
          mounts: [{String.t(), String.t()}],
          env: [{String.t(), String.t()}],
          network: String.t() | nil
        }

  @callback create_container(container_opts()) ::
              {:ok, String.t()} | {:error, term()}

  @callback start_container(String.t()) ::
              :ok | {:error, term()}

  @callback stop_container(String.t()) ::
              :ok | {:error, term()}

  @callback remove_container(String.t()) ::
              :ok | {:error, term()}

  @callback get_logs(String.t(), keyword()) ::
              {:ok, String.t()} | {:error, term()}
end
