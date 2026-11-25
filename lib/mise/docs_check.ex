defmodule Mise.DocsCheck do
  @moduledoc """
  The §9 documentation gate: required docs exist, relative links resolve, and
  user-facing docs contain no unresolved `TODO`/`FIXME`.

  `mix mise.docs_check` runs it in CI. Agent scaffolding (`AGENTS.md`,
  `CLAUDE.md`, `notes/`, `.claude/`) is never scanned; it is not shipped.
  Markdown styling is reviewed by humans rather than a linter.
  """

  @required ~w(
    README.md
    CONTRIBUTING.md
    SECURITY.md
    mise-spec.md
    docs/ARCHITECTURE.md
    docs/DATA_MODEL.md
    docs/API.md
    docs/PLANNER.md
    docs/NUTRITION_SAFETY.md
    docs/DEPLOYMENT.md
  )

  @scaffolding ~w(AGENTS.md CLAUDE.md COPILOT.md SYSTEM.md PROMPTS.md)

  @spec run(Path.t()) :: :ok | {:error, [String.t()]}
  def run(root \\ File.cwd!()) do
    root = Path.expand(root)
    files = docs(root)

    errors = missing(root) ++ broken_links(root, files) ++ todos(root, files)
    if errors == [], do: :ok, else: {:error, errors}
  end

  defp docs(root) do
    (Path.wildcard(Path.join(root, "*.md")) ++ Path.wildcard(Path.join(root, "docs/**/*.md")))
    |> Enum.reject(&(Path.basename(&1) in @scaffolding))
    |> Enum.uniq()
  end

  defp missing(root) do
    Enum.flat_map(@required, fn path ->
      if File.regular?(Path.join(root, path)), do: [], else: ["missing required doc: #{path}"]
    end)
  end

  defp broken_links(root, files) do
    Enum.flat_map(files, fn file -> broken_links_in(root, file) end)
  end

  defp broken_links_in(root, file) do
    file
    |> links()
    |> Enum.reject(fn {_line, target} ->
      skip_link?(target) or exists?(root, file, target)
    end)
    |> Enum.map(fn {line, target} ->
      "#{Path.relative_to(file, root)}:#{line}: broken link #{target}"
    end)
  end

  defp links(file) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reduce({[], false}, fn {line, number}, {found, fenced?} ->
      cond do
        fence_line?(line) -> {found, not fenced?}
        fenced? -> {found, fenced?}
        true -> {extract_links(line, number) ++ found, fenced?}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp extract_links(line, number) do
    ~r/!?\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)/
    |> Regex.scan(line, capture: :all_but_first)
    |> Enum.map(fn [target] -> {number, target |> String.trim() |> strip_fragment()} end)
  end

  defp strip_fragment(target) do
    target |> String.split("#", parts: 2) |> hd()
  end

  defp skip_link?(""), do: true
  defp skip_link?("#" <> _anchor), do: true
  defp skip_link?("//" <> _host), do: true
  defp skip_link?("/" <> _site_path), do: true

  defp skip_link?(target) do
    String.starts_with?(target, ["http://", "https://", "mailto:", "tel:"]) or
      String.contains?(target, ["{{", "<"])
  end

  defp exists?(_root, file, target) do
    Path.join(Path.dirname(file), target) |> Path.expand() |> File.exists?()
  end

  defp todos(root, files) do
    Enum.flat_map(files, fn file -> todos_in(root, file) end)
  end

  defp todos_in(root, file) do
    file
    |> visible_lines()
    |> Enum.filter(fn {line, _number} -> todo_line?(line) end)
    |> Enum.map(fn {_line, number} ->
      "#{Path.relative_to(file, root)}:#{number}: TODO/FIXME in shipped docs"
    end)
  end

  defp visible_lines(file) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reduce({[], false}, &collect_visible/2)
    |> elem(0)
    |> Enum.reverse()
  end

  defp collect_visible({line, number}, {visible, fenced?}) do
    cond do
      fence_line?(line) -> {visible, not fenced?}
      fenced? -> {visible, fenced?}
      true -> {[{line, number} | visible], fenced?}
    end
  end

  defp fence_line?(line) do
    trimmed = String.trim_leading(line)
    String.starts_with?(trimmed, "```") or String.starts_with?(trimmed, "~~~")
  end

  # Policy text often names the markers in inline code; that is documentation,
  # not an unresolved task. A bare marker still fails.
  defp todo_line?(line) do
    line
    |> String.replace(~r/`[^`]*`/, "")
    |> then(&Regex.match?(~r/\b(?:TODO|FIXME)\b/, &1))
  end
end
