defmodule Orchestrator.TestHelpers do
  @moduledoc false

  @doc """
  Creates a unique temp directory for test isolation.
  Returns the path. Registers an on_exit callback to clean up.
  """
  def tmp_dir!(prefix \\ "orchestrator_test") do
    dir = Path.join(System.tmp_dir!(), "#{prefix}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  @doc """
  Creates a project directory structure with `.ilyk3k/agents/` and optional subdirs.
  Returns the project path.
  """
  def tmp_project!(prefix \\ "orchestrator_test", opts \\ []) do
    dir = tmp_dir!(prefix)
    File.mkdir_p!(Path.join([dir, ".ilyk3k", "agents"]))

    if opts[:skills], do: File.mkdir_p!(Path.join([dir, ".ilyk3k", "skills"]))
    if opts[:docs], do: File.mkdir_p!(Path.join(dir, "docs/plans"))
    if opts[:beads], do: File.mkdir_p!(Path.join(dir, ".beads"))
    if opts[:runs], do: File.mkdir_p!(Path.join([dir, ".ilyk3k", "runs"]))

    dir
  end
end
