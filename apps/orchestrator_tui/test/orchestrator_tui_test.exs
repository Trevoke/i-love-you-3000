defmodule OrchestratorTuiTest do
  use ExUnit.Case
  doctest OrchestratorTui

  test "greets the world" do
    assert OrchestratorTui.hello() == :world
  end
end
