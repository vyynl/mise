defmodule Mise.Recipes.HtmlExtractor do
  @moduledoc """
  Deterministic HTML fallback for recipe pages.

  JSON-LD is preferred field by field, but real pages often omit ingredients,
  instructions, or times from their structured data while rendering them in
  static HTML. This extractor reads the common containers and, importantly,
  keeps `<p><strong>Pork:</strong></p>` headings as ingredient groups and
  instruction sections instead of flattening them into the lines.
  """

  @ingredient_containers [
    ".ingredients-list",
    ".recipe-ingredients",
    "[class*=ingredients]",
    "[id*=ingredients]"
  ]

  @instruction_containers [
    "[itemprop=recipeInstructions]",
    ".directions-list",
    "[class*=recipe-instructions]",
    "[class*=directions]",
    "[class*=instructions]",
    "[class*=method]"
  ]

  def extract(document) do
    %{
      title: title(document),
      ingredients: ingredients(document),
      instructions: instructions(document),
      servings: servings(document),
      image_url: image_url(document),
      times: times(document)
    }
  end

  defp title(document) do
    ["h1", "meta[property='og:title']", "title"]
    |> Enum.find_value(fn selector -> first_element_text(document, selector) end)
  end

  defp first_element_text(document, selector) do
    case Floki.find(document, selector) do
      [element | _] ->
        case element_text(element) do
          "" -> nil
          text -> text
        end

      _ ->
        nil
    end
  end

  defp ingredients(document) do
    container = first_container(document, @ingredient_containers)

    grouped =
      case container do
        nil -> []
        element -> walk_ingredient_container(element)
      end

    if grouped == [] do
      itemprop_ingredients(document)
    else
      grouped
    end
  end

  defp first_container(document, selectors) do
    Enum.find_value(selectors, fn selector ->
      document
      |> Floki.find(selector)
      |> Enum.find(fn element -> element_text(element) != "" end)
    end)
  end

  defp walk_ingredient_container(element) do
    element
    |> Floki.children()
    |> Enum.reduce({[], nil}, &ingredient_child/2)
    |> elem(0)
    |> Enum.reject(&(&1.raw == ""))
  end

  defp ingredient_child(child, {lines, group}) do
    case tag(child) do
      "p" ->
        {lines, strong_text(child) |> clean_heading_or(group)}

      tag when tag in ["ul", "ol"] ->
        {lines ++ list_lines(child, group), group}

      "li" ->
        {lines ++ line_from_li(child, group), group}

      _ ->
        {lines, group}
    end
  end

  defp clean_heading_or(nil, group), do: group
  defp clean_heading_or(heading, _group), do: clean_heading(heading)

  defp list_lines(list, group) do
    list
    |> Floki.find("li")
    |> Enum.flat_map(&line_from_li(&1, group))
  end

  defp line_from_li(li, group) do
    text = element_text(li)

    if text == "" do
      []
    else
      [%{raw: text, group_name: group}]
    end
  end

  defp itemprop_ingredients(document) do
    document
    |> Floki.find("[itemprop=recipeIngredient]")
    |> Enum.flat_map(fn element ->
      text =
        Floki.attribute(element, "content")
        |> List.first()
        |> case do
          nil -> element_text(element)
          value -> String.trim(value)
        end

      if text == "", do: [], else: [%{raw: text, group_name: nil}]
    end)
    |> Enum.uniq_by(& &1.raw)
  end

  defp instructions(document) do
    container = first_container(document, @instruction_containers)

    case container do
      nil -> ""
      element -> walk_instruction_container(element)
    end
  end

  defp walk_instruction_container(element) do
    {blocks, current, steps} =
      element
      |> Floki.children()
      |> Enum.reduce({[], nil, []}, &instruction_child/2)

    blocks
    |> flush_block(current, steps)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp instruction_child(child, {blocks, current, steps}) do
    case tag(child) do
      "p" -> instruction_paragraph(child, blocks, current, steps)
      tag when tag in ["ol", "ul"] -> instruction_list(child, blocks, current, steps)
      _ -> instruction_text(child, blocks, current, steps)
    end
  end

  defp instruction_paragraph(child, blocks, current, steps) do
    case strong_text(child) do
      nil ->
        instruction_text(child, blocks, current, steps)

      heading ->
        blocks = flush_block(blocks, current, steps)
        {blocks, clean_heading(heading), []}
    end
  end

  defp instruction_list(list, blocks, current, steps) do
    new_steps =
      list
      |> Floki.find("li")
      |> Enum.map(&element_text/1)
      |> Enum.reject(&(&1 == ""))

    {blocks, current, steps ++ new_steps}
  end

  defp instruction_text(child, blocks, current, steps) do
    case element_text(child) do
      "" -> {blocks, current, steps}
      text -> {blocks, current, steps ++ [text]}
    end
  end

  defp flush_block(blocks, nil, []), do: blocks
  defp flush_block(blocks, nil, steps), do: blocks ++ [numbered(steps)]
  defp flush_block(blocks, title, []), do: blocks ++ ["#{title}:"]
  defp flush_block(blocks, title, steps), do: blocks ++ ["#{title}:\n#{numbered(steps)}"]

  defp numbered(steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {step, index} -> "#{index}. #{step}" end)
  end

  defp servings(document) do
    ["[itemprop=recipeYield]", "meta[property='og:description']"]
    |> Enum.find_value(fn selector -> serving_value(document, selector) end) || 2
  end

  defp serving_value(document, selector) do
    case Floki.find(document, selector) do
      [element | _] ->
        value = Floki.attribute(element, "content") |> List.first() || element_text(element)

        case Regex.run(~r/\d+/, value) do
          [digits] -> String.to_integer(digits)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp image_url(document) do
    case Floki.find(document, "meta[property='og:image']") do
      [element | _] -> Floki.attribute(element, "content") |> List.first()
      _ -> nil
    end
  end

  defp times(document) do
    %{
      prep: time_value(document, "prepTime"),
      cook: time_value(document, "cookTime"),
      total: time_value(document, "totalTime")
    }
  end

  defp time_value(document, property) do
    selectors = [
      "meta[itemprop=#{property}]",
      "time[itemprop=#{property}]",
      "[itemprop=#{property}]"
    ]

    Enum.find_value(selectors, fn selector ->
      case Floki.find(document, selector) do
        [element | _] ->
          Floki.attribute(element, "content") |> List.first() ||
            Floki.attribute(element, "datetime") |> List.first() ||
            element_text(element)

        _ ->
          nil
      end
    end)
  end

  defp strong_text(element) do
    case Floki.find(element, "strong") do
      [strong | _] -> element_text(strong)
      _ -> nil
    end
  end

  defp clean_heading(heading) do
    heading
    |> String.trim()
    |> String.trim_trailing(":")
    |> String.replace(~r/^[^a-zA-Z]+/u, "")
    |> String.trim()
  end

  defp tag(element) do
    case element do
      {tag, _attrs, _children} -> tag
      _ -> nil
    end
  end

  defp element_text(element) do
    element
    |> Floki.text()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end
end
