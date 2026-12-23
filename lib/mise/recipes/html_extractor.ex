defmodule Mise.Recipes.HtmlExtractor do
  @moduledoc """
  Deterministic HTML fallback for recipe pages.

  JSON-LD is preferred field by field, but real pages often omit ingredients,
  instructions, or times from their structured data while rendering them in
  static HTML. This extractor reads the common containers and, importantly,
  keeps `<p><strong>Pork:</strong></p>` headings as ingredient groups and
  instruction sections instead of flattening them into the lines.

  Pages that render several recipes in one shared ingredients and directions
  container are split deterministically when repeated recipe-title headings
  appear at the top level of both containers. When the split is not reliable,
  `extract_many/1` returns the usual single extraction instead of guessing.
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

  @generic_headings ~w(ingredients directions instructions method notes note assembly)

  def extract(document) do
    %{
      title: title(document),
      description: description(document),
      ingredients: ingredients(document),
      instructions: instructions(document),
      servings: servings(document),
      image_url: image_url(document),
      times: times(document)
    }
  end

  @doc """
  Extracts one recipe, or several when a shared container pair has repeated
  recipe titles in both the ingredient and instruction blocks.
  """
  def extract_many(document) do
    ingredient_container = first_container(document, @ingredient_containers)
    instruction_container = first_container(document, @instruction_containers)

    with {_, _, _} <- ingredient_container,
         {_, _, _} <- instruction_container,
         titles when length(titles) >= 2 <-
           shared_recipe_titles(ingredient_container, instruction_container),
         {:ok, ingredient_chunks} <- split_children(ingredient_container, titles),
         {:ok, instruction_chunks} <- split_children(instruction_container, titles) do
      base = extract(document)

      Enum.map(titles, fn {key, title} ->
        build_split_extract(
          title,
          Map.fetch!(ingredient_chunks, key),
          Map.fetch!(instruction_chunks, key),
          base
        )
      end)
    else
      _ -> [extract(document)]
    end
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

  defp description(document) do
    ["meta[name='description']", "meta[property='og:description']"]
    |> Enum.find_value(fn selector ->
      document
      |> Floki.find(selector)
      |> List.first()
      |> meta_content()
    end)
  end

  defp meta_content(nil), do: nil

  defp meta_content(element) do
    element
    |> Floki.attribute("content")
    |> List.first()
    |> trim_blank()
  end

  defp trim_blank(nil), do: nil

  defp trim_blank(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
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
    element |> Floki.children() |> walk_ingredient_children()
  end

  defp walk_ingredient_children(children) do
    children
    |> Enum.reduce({[], nil}, &ingredient_child/2)
    |> elem(0)
    |> Enum.reject(&(&1.raw == ""))
  end

  defp ingredient_child(child, {lines, group}) do
    case tag(child) do
      "p" ->
        {lines, strong_text(child) |> clean_heading_or(group)}

      tag when tag in ["h1", "h2", "h3", "h4", "h5", "h6"] ->
        {lines, clean_heading(element_text(child))}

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
    element |> Floki.children() |> walk_instruction_children()
  end

  defp walk_instruction_children(children) do
    {blocks, current, steps} =
      children
      |> Enum.reduce({[], nil, []}, &instruction_child/2)

    blocks
    |> flush_block(current, steps)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp instruction_child(child, {blocks, current, steps}) do
    case tag(child) do
      "p" ->
        instruction_paragraph(child, blocks, current, steps)

      tag when tag in ["ol", "ul"] ->
        instruction_list(child, blocks, current, steps)

      tag when tag in ["h1", "h2", "h3", "h4", "h5", "h6"] ->
        blocks = flush_block(blocks, current, steps)
        {blocks, clean_heading(element_text(child)), []}

      _ ->
        instruction_text(child, blocks, current, steps)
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

  # ---------------------------------------------------------------------------
  # Multi-recipe HTML splitting
  # ---------------------------------------------------------------------------

  defp shared_recipe_titles(ingredient_container, instruction_container) do
    ingredient_titles = container_titles(ingredient_container)
    instruction_keys = MapSet.new(container_titles(instruction_container), &elem(&1, 0))

    ingredient_titles
    |> Enum.filter(fn {key, _title} -> MapSet.member?(instruction_keys, key) end)
    |> Enum.uniq_by(&elem(&1, 0))
  end

  defp container_titles(container) do
    container
    |> Floki.children()
    |> Enum.flat_map(fn child ->
      case recipe_heading(child) do
        nil -> []
        {key, title} -> [{key, title}]
      end
    end)
  end

  defp recipe_heading(child) do
    case heading_text(child) do
      nil ->
        nil

      text ->
        trimmed = String.trim(text)
        key = normalize_title(trimmed)

        if key == "" or String.ends_with?(trimmed, ":") or metadata_heading?(trimmed) or
             key in @generic_headings or String.length(key) > 100 do
          nil
        else
          {key, trimmed}
        end
    end
  end

  defp heading_text(child) do
    case tag(child) do
      "p" ->
        if strong_text(child), do: element_text(child), else: nil

      tag when tag in ["h1", "h2", "h3", "h4", "h5", "h6"] ->
        element_text(child)

      _ ->
        nil
    end
  end

  defp normalize_title(text) do
    text
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/\s+/u, " ")
  end

  defp metadata_heading?(text) do
    Regex.match?(~r/^(prep|cook|total)\s+time\b/i, text) or
      Regex.match?(~r/^(serves|servings|yield)\b/i, text)
  end

  defp split_children(container, titles) do
    keys = MapSet.new(titles, &elem(&1, 0))

    chunks =
      container
      |> Floki.children()
      |> Enum.reduce([], fn child, chunks ->
        key = child_title_key(child)

        cond do
          key && MapSet.member?(keys, key) ->
            [{key, [child]} | chunks]

          chunks == [] ->
            chunks

          true ->
            [{current_key, children} | rest] = chunks
            [{current_key, [child | children]} | rest]
        end
      end)
      |> Enum.reverse()
      |> Enum.map(fn {key, children} -> {key, Enum.reverse(children)} end)

    found = chunks |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    expected = Enum.map(titles, &elem(&1, 0))

    if MapSet.equal?(MapSet.new(found), MapSet.new(expected)) and
         length(found) == length(expected) do
      {:ok, Map.new(chunks)}
    else
      :error
    end
  end

  defp child_title_key(child) do
    case recipe_heading(child) do
      {key, _title} -> key
      nil -> nil
    end
  end

  defp build_split_extract(title, ingredient_children, instruction_children, base) do
    metadata = recipe_metadata(ingredient_children)
    {_title_child, ingredient_rest} = List.pop_at(ingredient_children, 0)
    {_title_child, instruction_rest} = List.pop_at(instruction_children, 0)

    ingredient_lines =
      ingredient_rest
      |> Enum.reject(&metadata_heading_child?/1)
      |> walk_ingredient_children()

    instruction_text =
      instruction_rest
      |> Enum.reject(&metadata_heading_child?/1)
      |> walk_instruction_children()

    %{
      title: title,
      description: nil,
      ingredients: ingredient_lines,
      instructions: instruction_text,
      servings: metadata.servings || base.servings,
      image_url: base.image_url,
      times: %{
        prep: metadata.prep || base.times.prep,
        cook: metadata.cook || base.times.cook,
        total: metadata.total || base.times.total
      }
    }
  end

  defp recipe_metadata(children) do
    Enum.reduce(
      children,
      %{prep: nil, cook: nil, total: nil, servings: nil},
      fn child, metadata ->
        case heading_text(child) do
          nil -> metadata
          text -> merge_metadata(metadata, text)
        end
      end
    )
  end

  defp merge_metadata(metadata, text) do
    cond do
      match = Regex.run(~r/^prep\s+time\s*[:\-]\s*(.+)$/i, String.trim(text)) ->
        [_, value] = match
        %{metadata | prep: String.trim(value)}

      match = Regex.run(~r/^cook\s+time\s*[:\-]\s*(.+)$/i, String.trim(text)) ->
        [_, value] = match
        %{metadata | cook: String.trim(value)}

      match = Regex.run(~r/^total\s+time\s*[:\-]\s*(.+)$/i, String.trim(text)) ->
        [_, value] = match
        %{metadata | total: String.trim(value)}

      match = Regex.run(~r/^(?:serves|servings|yield)\s*[:\-]\s*(.+)$/i, String.trim(text)) ->
        [_, value] = match
        [digits | _] = Regex.run(~r/\d+/, value) || [nil]
        %{metadata | servings: parse_integer(digits)}

      true ->
        metadata
    end
  end

  defp parse_integer(nil), do: nil

  defp parse_integer(digits) do
    case Integer.parse(digits) do
      {value, _} when value > 0 -> value
      _ -> nil
    end
  end

  defp metadata_heading_child?(child) do
    case heading_text(child) do
      nil -> false
      text -> metadata_heading?(String.trim(text))
    end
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
