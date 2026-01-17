defmodule OrchestratorWeb.Skills do
  @moduledoc """
  Manages skill markdown files.
  """

  defmodule Skill do
    defstruct [:filename, :name, :description, :content]
  end

  @skills_dir ".i-love-you-3000/skills"

  def load(project_path, filename) do
    path = Path.join([project_path, @skills_dir, filename])

    case File.read(path) do
      {:ok, content} -> parse_skill(filename, content)
      _ -> nil
    end
  end

  def save(project_path, filename, %Skill{} = skill) do
    dir = Path.join(project_path, @skills_dir)
    File.mkdir_p!(dir)

    path = Path.join(dir, filename)
    content = format_skill(skill)
    File.write!(path, content)
  end

  def list(project_path) do
    dir = Path.join(project_path, @skills_dir)

    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".md"))
        |> Enum.map(&load(project_path, &1))
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  end

  def delete(project_path, filename) do
    path = Path.join([project_path, @skills_dir, filename])
    File.rm(path)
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
