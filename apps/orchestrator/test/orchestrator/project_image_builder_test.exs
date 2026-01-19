defmodule Orchestrator.ProjectImageBuilderTest do
  use ExUnit.Case, async: false

  alias Orchestrator.ProjectImageBuilder

  setup do
    test_dir = Path.join(System.tmp_dir!(), "proj_builder_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(test_dir, ".i-love-you-3000"))

    on_exit(fn -> File.rm_rf!(test_dir) end)

    %{project_path: test_dir, project_name: "test-proj-#{System.unique_integer([:positive])}"}
  end

  describe "build_with_retry/4" do
    test "module and function exist" do
      # Verify the module exists and exports build_with_retry/4
      assert function_exported?(ProjectImageBuilder, :build_with_retry, 4)
    end
  end
end
