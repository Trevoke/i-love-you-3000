defmodule OrchestratorWeb.Skills do
  @moduledoc """
  Manages skill directories.

  Skills are stored as directories containing SKILL.md:
    .i-love-you-3000/skills/
      brainstorming/
        SKILL.md
      write-plan/
        SKILL.md
  """

  defmodule Skill do
    @moduledoc "Represents a skill with its metadata and content."
    defstruct [:filename, :name, :description, :content]
  end

  @skills_dir ".i-love-you-3000/skills"

  def load(project_path, skill_name) do
    # skill_name is the directory name (e.g., "brainstorming")
    skill_file = Path.join([project_path, @skills_dir, skill_name, "SKILL.md"])

    case File.read(skill_file) do
      {:ok, content} -> parse_skill(skill_name, content)
      _ -> nil
    end
  end

  def save(project_path, skill_name, %Skill{} = skill) do
    skill_dir = Path.join([project_path, @skills_dir, skill_name])
    File.mkdir_p!(skill_dir)

    path = Path.join(skill_dir, "SKILL.md")
    content = format_skill(skill)
    File.write!(path, content)
  end

  def list(project_path) do
    dir = Path.join(project_path, @skills_dir)

    case File.ls(dir) do
      {:ok, entries} ->
        entries
        |> Enum.filter(fn entry ->
          # Only include directories that contain SKILL.md
          skill_path = Path.join([dir, entry, "SKILL.md"])
          File.exists?(skill_path)
        end)
        |> Enum.map(&load(project_path, &1))
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  end

  def delete(project_path, skill_name) do
    skill_dir = Path.join([project_path, @skills_dir, skill_name])
    File.rm_rf(skill_dir)
  end

  defp parse_skill(filename, content) do
    case String.split(content, ~r/^---\s*$/m, parts: 3) do
      ["", frontmatter, body] ->
        meta = parse_frontmatter(frontmatter)

        %Skill{
          filename: filename,
          name: Map.get(meta, "name", filename),
          description: Map.get(meta, "description", ""),
          content: String.trim(body)
        }

      _ ->
        %Skill{
          filename: filename,
          name: filename,
          description: "",
          content: String.trim(content)
        }
    end
  end

  defp parse_frontmatter(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn line ->
      case String.split(line, ":", parts: 2) do
        [key, value] -> {String.trim(key), String.trim(value)}
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Map.new()
  end

  defp format_skill(%Skill{name: name, description: description, content: content}) do
    """
    ---
    name: #{name}
    description: #{description}
    ---

    #{content}
    """
  end
end
