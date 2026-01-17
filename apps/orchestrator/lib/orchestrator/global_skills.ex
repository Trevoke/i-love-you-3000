defmodule Orchestrator.GlobalSkills do
  @moduledoc """
  Manages global skills stored in ~/.i-love-you-3000/skills/.

  Skills are directories containing SKILL.md files.
  """

  @default_base_dir Path.join(System.user_home!(), ".i-love-you-3000")

  @doc """
  Lists available skill names.
  """
  @spec list(String.t()) :: [String.t()]
  def list(base_dir \\ @default_base_dir) do
    skills_dir = Path.join(base_dir, "skills")

    case File.ls(skills_dir) do
      {:ok, entries} ->
        entries
        |> Enum.filter(fn entry ->
          path = Path.join(skills_dir, entry)
          File.dir?(path) && File.exists?(Path.join(path, "SKILL.md"))
        end)

      {:error, :enoent} ->
        []
    end
  end

  @doc """
  Returns the full path to a skill directory.
  """
  @spec skill_path(String.t(), String.t()) :: String.t()
  def skill_path(skill_name, base_dir \\ @default_base_dir) do
    Path.join([base_dir, "skills", skill_name])
  end
end
