defmodule Orchestrator.ProjectSettingsTest do
  use ExUnit.Case, async: true

  alias Orchestrator.ProjectSettings

  setup do
    # Use runtime path generation for test isolation
    test_project =
      Path.join(System.tmp_dir!(), "project_settings_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(test_project, ".i-love-you-3000"))
    on_exit(fn -> File.rm_rf!(test_project) end)
    %{project_path: test_project}
  end

  describe "load/1" do
    test "returns defaults when no settings file exists", %{project_path: project_path} do
      settings = ProjectSettings.load(project_path)

      assert settings.max_workers == 3
    end

    test "loads settings from file", %{project_path: project_path} do
      File.write!(
        Path.join([project_path, ".i-love-you-3000", "settings.json"]),
        ~s|{"max_workers": 5}|
      )

      settings = ProjectSettings.load(project_path)
      assert settings.max_workers == 5
    end
  end

  describe "save/2" do
    test "persists settings to file", %{project_path: project_path} do
      settings = %ProjectSettings{max_workers: 7}
      :ok = ProjectSettings.save(project_path, settings)

      loaded = ProjectSettings.load(project_path)
      assert loaded.max_workers == 7
    end
  end
end
