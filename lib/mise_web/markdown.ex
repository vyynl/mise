defmodule MiseWeb.Markdown do
  @moduledoc """
  Small, safe Markdown renderer for user-authored text blocks.

  Supports headings, paragraphs, emphasis, inline code, links, blockquotes,
  lists, fenced code blocks, horizontal rules, and pipe tables. Raw HTML is
  escaped before markup is generated, and links are limited to http(s),
  mailto, site-relative, or fragment targets.
  """

  import Phoenix.HTML, only: [raw: 1]

  @doc "Renders a Markdown document to safe HTML."
  def to_html(nil), do: raw("")

  def to_html(text) when is_binary(text) do
    html =
      text
      |> normalize()
      |> parse_blocks()
      |> Enum.map(&render_block/1)
      |> IO.iodata_to_binary()

    raw(html)
  end

  def to_html(_text), do: raw("")

  @doc "Renders inline Markdown (for a single step or label) to safe HTML."
  def inline_to_html(nil), do: raw("")

  def inline_to_html(text) when is_binary(text) do
    text
    |> normalize_inline()
    |> escape_html()
    |> render_inline_escaped()
    |> raw()
  end

  def inline_to_html(_text), do: raw("")

  @doc "Plain-text preview for cards and excerpts."
  def plain_text(nil), do: nil

  def plain_text(text) when is_binary(text) do
    text =
      text
      |> String.replace(~r/```.*?```/su, " ")
      |> String.replace(~r/!\[([^\]]*)\]\([^)]*\)/u, "\\1")
      |> String.replace(~r/\[([^\]]+)\]\([^)]*\)/u, "\\1")
      |> String.replace(~r/^\s{0,3}\#{1,6}\s+/mu, "")
      |> String.replace(~r/^\s{0,3}>\s?/mu, "")
      |> String.replace(~r/^\s*(?:[-*+]|\d+[.)])\s+/mu, "")
      |> String.replace(~r/^\s*\|?[-:\s|]+\|?\s*$/mu, "")
      |> String.replace(~r/\|/u, " ")
      |> String.replace(~r/[*_~`]/u, "")
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    if text == "", do: nil, else: text
  end

  def plain_text(_text), do: nil

  defp normalize(text) do
    text
    |> String.replace(~r/\r\n?/u, "\n")
    |> String.replace(~r/[ \t]+$/mu, "")
    |> String.trim()
  end

  defp normalize_inline(text), do: text |> String.replace(~r/\r\n?/u, "\n") |> String.trim()

  # ---------------------------------------------------------------------------
  # Block parsing
  # ---------------------------------------------------------------------------

  defp parse_blocks(""), do: []

  defp parse_blocks(text) do
    text
    |> String.split("\n")
    |> parse_lines([])
  end

  defp parse_lines([], acc), do: Enum.reverse(acc)

  defp parse_lines([line | rest] = lines, acc) do
    if String.trim(line) == "" do
      parse_lines(rest, acc)
    else
      {block, remaining} = take_next_block(lines)
      parse_lines(remaining, [block | acc])
    end
  end

  defp take_next_block([line | rest] = lines) do
    cond do
      match = code_fence(line) ->
        {lang, code_lines, rest} = take_code_block(rest, match, [])
        {{:code, lang, code_lines}, rest}

      match = heading_line(line) ->
        {level, text} = match
        {{:heading, level, text}, rest}

      horizontal_rule?(line) ->
        {:hr, rest}

      table_start?(lines) ->
        take_table(lines)

      blockquote_line?(line) ->
        {quote_lines, rest} = take_blockquote([line | rest], [])
        {{:blockquote, quote_lines}, rest}

      ul_item(line) ->
        {items, rest} = take_list(rest, :ul, [ul_item(line)])
        {{:ul, items}, rest}

      ol_item(line) ->
        {items, rest} = take_list(rest, :ol, [ol_item(line)])
        {{:ol, items}, rest}

      true ->
        {paragraph_lines, rest} = take_paragraph([line], rest)
        {{:paragraph, paragraph_lines}, rest}
    end
  end

  defp code_fence(line) do
    case Regex.run(~r/^\s*```([^\s`]*)\s*$/u, line) do
      [_, lang] -> lang
      _other -> nil
    end
  end

  defp take_code_block([], lang, acc), do: {lang, Enum.reverse(acc), []}

  defp take_code_block([line | rest], lang, acc) do
    if Regex.match?(~r/^\s*```\s*$/u, line) do
      {lang, Enum.reverse(acc), rest}
    else
      take_code_block(rest, lang, [line | acc])
    end
  end

  defp heading_line(line) do
    case Regex.run(~r/^\s{0,3}(\#{1,6})\s+(.+?)\s*#*\s*$/u, line) do
      [_, hashes, text] -> {String.length(hashes), String.trim(text)}
      _other -> nil
    end
  end

  defp horizontal_rule?(line) do
    Regex.match?(~r/^\s{0,3}(?:[-*_]\s*){3,}$/u, line)
  end

  defp blockquote_line?(line), do: Regex.match?(~r/^\s{0,3}>\s?/u, line)

  defp take_blockquote([], acc), do: {Enum.reverse(acc), []}

  defp take_blockquote([line | rest], acc) do
    if blockquote_line?(line) do
      take_blockquote(rest, [String.replace(line, ~r/^\s{0,3}>\s?/u, "") | acc])
    else
      {Enum.reverse(acc), [line | rest]}
    end
  end

  defp ul_item(line) do
    case Regex.run(~r/^\s{0,3}[-*+]\s+(.+)$/u, line) do
      [_, text] -> String.trim(text)
      _other -> nil
    end
  end

  defp ol_item(line) do
    case Regex.run(~r/^\s{0,3}\d+[.)]\s+(.+)$/u, line) do
      [_, text] -> String.trim(text)
      _other -> nil
    end
  end

  defp take_list(rest, kind, items), do: do_take_list(rest, kind, items)

  defp do_take_list([], _kind, items), do: {Enum.reverse(items), []}

  defp do_take_list([line | rest] = _lines, kind, items) do
    item = if kind == :ul, do: ul_item(line), else: ol_item(line)

    if item do
      do_take_list(rest, kind, [item | items])
    else
      {Enum.reverse(items), [line | rest]}
    end
  end

  defp take_paragraph(lines, []), do: {Enum.reverse(lines), []}

  defp take_paragraph(lines, [line | rest] = remaining) do
    cond do
      String.trim(line) == "" ->
        {Enum.reverse(lines), remaining}

      starts_block?(line, remaining) ->
        {Enum.reverse(lines), remaining}

      true ->
        take_paragraph([line | lines], rest)
    end
  end

  defp starts_block?(line, remaining) do
    code_fence(line) || heading_line(line) || horizontal_rule?(line) ||
      table_start?([line | remaining]) || blockquote_line?(line) || ul_item(line) ||
      ol_item(line)
  end

  # ---------------------------------------------------------------------------
  # Pipe tables
  # ---------------------------------------------------------------------------

  defp table_start?([header, separator | _rest]) do
    String.contains?(header, "|") and separator_row?(separator)
  end

  defp table_start?(_lines), do: false

  defp separator_row?(line) do
    cells = split_table_row(line)
    cells != [] and Enum.all?(cells, &Regex.match?(~r/^:?-{3,}:?$/u, &1))
  end

  defp take_table([header_line, separator_line | rest]) do
    headers = split_table_row(header_line)
    alignments = separator_line |> split_table_row() |> Enum.map(&cell_alignment/1)
    {rows, rest} = take_table_rows(rest, [])
    {normalize_table_rows(headers, alignments, rows), rest}
  end

  defp take_table_rows([], acc), do: {Enum.reverse(acc), []}

  defp take_table_rows([line | rest] = _lines, acc) do
    if String.trim(line) != "" and String.contains?(line, "|") do
      take_table_rows(rest, [split_table_row(line) | acc])
    else
      {Enum.reverse(acc), [line | rest]}
    end
  end

  defp normalize_table_rows(headers, alignments, rows) do
    column_count = length(headers)

    rows =
      Enum.map(rows, fn row ->
        row
        |> Enum.take(column_count)
        |> then(fn cells -> cells ++ List.duplicate("", column_count - length(cells)) end)
      end)

    {:table, headers, alignments, rows}
  end

  defp split_table_row(line) do
    line
    |> String.trim()
    |> String.trim_leading("|")
    |> String.trim_trailing("|")
    |> String.split(~r/(?<!\\)\|/u)
    |> Enum.map(&(&1 |> String.trim() |> String.replace("\\|", "|")))
  end

  defp cell_alignment(cell) do
    cond do
      String.starts_with?(cell, ":") and String.ends_with?(cell, ":") -> :center
      String.ends_with?(cell, ":") -> :right
      true -> :left
    end
  end

  # ---------------------------------------------------------------------------
  # HTML rendering
  # ---------------------------------------------------------------------------

  defp render_block({:code, _lang, lines}) do
    "<pre><code>#{lines |> Enum.join("\n") |> escape_html()}</code></pre>"
  end

  defp render_block({:heading, level, text}) do
    tag = "h#{min(level + 1, 6)}"
    "<#{tag}>#{inline(text)}</#{tag}>"
  end

  defp render_block(:hr), do: "<hr />"

  defp render_block({:paragraph, lines}) do
    "<p>#{lines |> Enum.join("\n") |> inline()}</p>"
  end

  defp render_block({:blockquote, lines}) do
    inner =
      lines
      |> Enum.join("\n")
      |> parse_blocks()
      |> Enum.map(&render_block/1)
      |> IO.iodata_to_binary()

    "<blockquote>#{inner}</blockquote>"
  end

  defp render_block({:ul, items}) do
    "<ul>" <>
      Enum.map_join(items, "", fn item -> "<li>#{inline(item)}</li>" end) <> "</ul>"
  end

  defp render_block({:ol, items}) do
    "<ol>" <>
      Enum.map_join(items, "", fn item -> "<li>#{inline(item)}</li>" end) <> "</ol>"
  end

  defp render_block({:table, headers, alignments, rows}) do
    alignment_for = fn index ->
      Enum.at(alignments, index, :left)
    end

    head =
      headers
      |> Enum.with_index()
      |> Enum.map_join("", fn {cell, index} ->
        "<th#{alignment_attr(alignment_for.(index))}>#{inline(cell)}</th>"
      end)

    body =
      Enum.map_join(rows, "", fn row ->
        cells =
          row
          |> Enum.with_index()
          |> Enum.map_join("", fn {cell, index} ->
            "<td#{alignment_attr(alignment_for.(index))}>#{inline(cell)}</td>"
          end)

        "<tr>#{cells}</tr>"
      end)

    "<div class=\"table-wrap\"><table><thead><tr>#{head}</tr></thead><tbody>#{body}</tbody></table></div>"
  end

  defp alignment_attr(:center), do: ~s( class="text-center")
  defp alignment_attr(:right), do: ~s( class="text-right")
  defp alignment_attr(_left), do: ""

  # ---------------------------------------------------------------------------
  # Inline parsing (input is already HTML-escaped)
  # ---------------------------------------------------------------------------

  @inline_token ~r/(`[^`]+`|!?\[[^\]]*\]\([^)]+\)|\*\*[^*]+\*\*|__[^_]+__|\*[^*\n]+\*|_[^_\n]+_)/u

  defp inline(text) do
    text
    |> escape_html()
    |> render_inline_escaped()
  end

  defp render_inline_escaped(text) do
    @inline_token
    |> Regex.split(text, include_captures: true, trim: true)
    |> Enum.map_join("", &render_inline_token/1)
  end

  defp render_inline_token("`" <> rest = token) do
    if String.ends_with?(token, "`") do
      inner = rest |> String.trim_trailing("`")
      "<code>#{inner}</code>"
    else
      escape_newlines(token)
    end
  end

  defp render_inline_token("![" <> _ = token) do
    case Regex.run(~r/^!\[([^\]]*)\]\(([^)]+)\)$/u, token) do
      [_, alt, url] ->
        if safe_url?(url) do
          ~s(<img src="#{url}" alt="#{alt}" loading="lazy" />)
        else
          alt
        end

      _other ->
        token
    end
  end

  defp render_inline_token("[" <> _ = token) do
    case Regex.run(~r/^\[([^\]]+)\]\(([^)]+)\)$/u, token) do
      [_, label, url] ->
        if safe_url?(url) do
          ~s(<a href="#{String.trim(url)}">#{render_inline_escaped(label)}</a>)
        else
          render_inline_escaped(label)
        end

      _other ->
        escape_newlines(token)
    end
  end

  defp render_inline_token("**" <> rest = token) do
    if String.ends_with?(token, "**") do
      inner = rest |> String.trim_trailing("**")
      "<strong>#{render_inline_escaped(inner)}</strong>"
    else
      escape_newlines(token)
    end
  end

  defp render_inline_token("__" <> rest = token) do
    if String.ends_with?(token, "__") do
      inner = rest |> String.trim_trailing("__")
      "<strong>#{render_inline_escaped(inner)}</strong>"
    else
      escape_newlines(token)
    end
  end

  defp render_inline_token("*" <> rest = token) do
    if String.ends_with?(token, "*") do
      inner = rest |> String.trim_trailing("*")
      "<em>#{render_inline_escaped(inner)}</em>"
    else
      escape_newlines(token)
    end
  end

  defp render_inline_token("_" <> rest = token) do
    if String.ends_with?(token, "_") do
      inner = rest |> String.trim_trailing("_")
      "<em>#{render_inline_escaped(inner)}</em>"
    else
      escape_newlines(token)
    end
  end

  defp render_inline_token(token), do: escape_newlines(token)

  defp escape_newlines(token), do: String.replace(token, "\n", "<br />")

  defp safe_url?(url) do
    trimmed = String.trim(url)

    cond do
      Regex.match?(~r/^(?:https?:\/\/|mailto:|#)/i, trimmed) ->
        true

      String.starts_with?(trimmed, "/") ->
        not String.starts_with?(trimmed, "//") and not String.contains?(trimmed, "\\")

      true ->
        false
    end
  end

  defp escape_html(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end
end
