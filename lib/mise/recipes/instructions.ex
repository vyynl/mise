defmodule Mise.Recipes.Instructions do
  @moduledoc """
  Parses stored instruction text into named sections with numbered steps.

  Imports arrive as plain text, often with headings (`Pork:`, `## Sauce`) and
  numbered items (`1. ...`). The recipe pages render those as structured
  sections: a named heading, an optional ingredient list for that section, then
  individually numbered steps. Sections without ingredients (for example a
  `Note` section) render without an ingredient block.

  Legacy recipes with simple blank-line-separated paragraphs still parse as one
  untitled section with numbered steps.
  """

  alias Mise.Recipes.RecipeIngredient
  alias Mise.Text

  @title_stopwords ~w(a an and for in of on the to with)

  defmodule Section do
    @moduledoc "One display section of a recipe."
    defstruct title: nil, ingredients: [], steps: []

    @type step :: %{text: String.t(), numbered: boolean()}
    @type t :: %__MODULE__{
            title: String.t() | nil,
            ingredients: [Mise.Recipes.RecipeIngredient.t()],
            steps: [step()]
          }
  end

  @doc """
  Builds sections by aligning ingredient groups with instruction headings.

  Ingredient groups with no matching instruction heading still become their own
  ingredient-only sections, preserving their order.
  """
  @spec sections(String.t() | nil, [Mise.Recipes.RecipeIngredient.t()]) :: [Section.t()]
  def sections(instructions, ingredients) when is_list(ingredients) do
    parsed = parse(instructions)
    groups = RecipeIngredient.grouped(ingredients)

    {sections, leftover_groups} =
      Enum.map_reduce(parsed, groups, fn section, groups ->
        {matched, rest} = take_matching_group(section.title, groups)
        lines = Enum.flat_map(matched, fn {_group, lines} -> lines end)
        {%Section{title: section.title, steps: section.steps, ingredients: lines}, rest}
      end)

    extra =
      Enum.map(leftover_groups, fn {group, lines} ->
        %Section{title: group, ingredients: lines, steps: []}
      end)

    sections ++ extra
  end

  @doc """
  Normalizes imported text line endings and strips control characters that
  should not reach recipe pages or edit fields.
  """
  def normalize_text(nil), do: nil

  def normalize_text(text) when is_binary(text) do
    text
    |> Text.decode_entities()
    |> String.replace(~r/\r\n?/u, "\n")
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F]/u, "")
    |> String.replace(~r/[ \t]+\n/u, "\n")
    |> String.replace(~r/\n{3,}/u, "\n\n")
    |> String.trim()
  end

  def normalize_text(text), do: text |> to_string() |> normalize_text()

  @doc "Parses instruction text into untitled or named sections with steps."
  @spec parse(String.t() | nil) :: [Section.t()]
  def parse(nil), do: []

  def parse(text) when is_binary(text) do
    {sections, current} =
      text
      |> normalize_text()
      |> String.split("\n")
      |> Enum.reduce({[], %{title: nil, steps: []}}, fn raw_line, {sections, current} ->
        line = String.trim(raw_line)

        cond do
          line == "" ->
            {sections, current}

          title = heading(line) ->
            {push_section(sections, current), %{title: title, steps: []}}

          true ->
            {sections, %{current | steps: current.steps ++ [parse_step(line)]}}
        end
      end)

    sections
    |> push_section(current)
    |> Enum.reverse()
    |> Enum.map(fn section ->
      %Section{title: section.title, steps: section.steps, ingredients: []}
    end)
  end

  def parse(_text), do: []

  @doc "Whether steps in this section should render with numbered markers."
  def numbering?(%Section{title: nil}), do: true

  def numbering?(%Section{title: title}) do
    String.downcase(String.trim(title)) not in [
      "note",
      "notes",
      "tip",
      "tips",
      "variation",
      "variations",
      "serving suggestion"
    ]
  end

  defp push_section(sections, %{title: nil, steps: []}), do: sections
  defp push_section(sections, section), do: [section | sections]

  @bare_headings ~w(note notes tip tips variation variations serving servings serving\ suggestion garnish)

  defp heading(line) do
    cond do
      match = Regex.run(~r/^\#{1,6}\s+(.+)$/u, line) ->
        [_, title] = match
        clean_title(title)

      Regex.match?(~r/^[^0-9\-\*•].{0,78}:$/u, line) and not String.contains?(line, ". ") ->
        clean_title(line)

      String.downcase(line) in @bare_headings ->
        clean_title(line)

      true ->
        nil
    end
  end

  defp clean_title(title) do
    title
    |> String.trim()
    |> String.trim_trailing(":")
    |> String.trim()
    |> then(fn value -> if value == "", do: nil, else: value end)
  end

  defp parse_step(line) do
    cond do
      match = Regex.run(~r/^\d+[.)]\s+(.+)$/u, line) ->
        [_, text] = match
        %{text: String.trim(text), numbered: true}

      match = Regex.run(~r/^[-*•]\s+(.+)$/u, line) ->
        [_, text] = match
        %{text: String.trim(text), numbered: false}

      true ->
        %{text: line, numbered: true}
    end
  end

  defp take_matching_group(title, groups) do
    key = title_key(title)

    case Enum.find_index(groups, fn {group, _lines} -> title_key(group) == key end) do
      index when is_integer(index) ->
        take_group_at(groups, index)

      nil ->
        take_fuzzy_group(title, groups)
    end
  end

  defp take_fuzzy_group(title, groups) do
    section_tokens = title_tokens(title)

    scored =
      groups
      |> Enum.with_index()
      |> Enum.map(fn {{group, _lines}, index} ->
        {title_similarity(section_tokens, title_tokens(group)), index}
      end)
      |> Enum.filter(fn {score, _index} -> score >= 0.5 end)
      |> Enum.sort_by(fn {score, index} -> {-score, index} end)

    case scored do
      [{_score, index} | _rest] -> take_group_at(groups, index)
      [] -> {[], groups}
    end
  end

  defp take_group_at(groups, index) do
    {matched, rest} = List.pop_at(groups, index)
    {[matched], rest}
  end

  defp title_similarity(left, right) do
    cond do
      left == [] or right == [] ->
        0.0

      left == right ->
        1.0

      true ->
        overlap = Enum.count(left, &(&1 in right))
        denominator = min(length(left), length(right))
        overlap / denominator
    end
  end

  defp title_tokens(title) do
    title
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.split(" ", trim: true)
    |> Enum.reject(&(&1 in @title_stopwords))
    |> Enum.map(&singularize/1)
    |> Enum.uniq()
  end

  defp singularize(word) do
    case String.length(word) do
      length when length > 3 ->
        if String.ends_with?(word, "s"), do: String.trim_trailing(word, "s"), else: word

      _ ->
        word
    end
  end

  defp title_key(nil), do: nil

  defp title_key(title) do
    title
    |> to_string()
    |> String.trim()
    |> String.trim_trailing(":")
    |> String.downcase()
  end
end
