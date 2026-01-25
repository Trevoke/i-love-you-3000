defmodule ILoveYou3000.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.1.0",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      listeners: [Phoenix.CodeReloader],
      # Build outside Docker Desktop's VirtioFS share for faster compilation
      build_path: "/tmp/i-love-you-3000/_build",
      deps_path: "/tmp/i-love-you-3000/deps"
    ]
  end

  # Dependencies listed here are available only for this
  # project and cannot be accessed from applications inside
  # the apps folder.
  #
  # Run "mix help deps" for examples and options.
  defp deps do
    []
  end
end
