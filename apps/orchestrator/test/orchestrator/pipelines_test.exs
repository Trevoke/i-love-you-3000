defmodule Orchestrator.PipelinesTest do
  use ExUnit.Case, async: true

  describe "PipelineRegistry" do
    test "PipelineRegistry is started by application" do
      # Registry should be running
      assert Process.whereis(Orchestrator.PipelineRegistry) != nil
    end
  end
end
