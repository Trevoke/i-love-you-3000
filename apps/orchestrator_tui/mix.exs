defmodule OrchestratorTui.MixProject do
  use Mix.Project

  def project do
    [
      app: :orchestrator_tui,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger],
      mod: {OrchestratorTui.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:term_ui, "~> 0.2"},
      {:websocket_client, "~> 1.5"},
      {:jason, "~> 1.4"}
    ]
  end
end
