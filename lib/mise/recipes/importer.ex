defmodule Mise.Recipes.Importer do
  @moduledoc """
  Recipe URL import: schema.org JSON-LD merged field by field with an HTML
  fallback.

  `fetch/2` returns a **proposal** map; nothing is written. JSON-LD is input,
  not an all-or-nothing answer: a `Recipe` node that omits ingredients,
  instructions, or times falls back per field, and every field records where it
  came from. The review screen calls `Mise.Recipes.commit_import/3` after the
  user corrects anything.

  Decomposition is deliberately conservative. A `HowToSection` is only proposed
  as a component when the section owns ingredient data (or an adapter marks it);
  generic phase headings such as `Cooking:` and `Serving:` stay inline in the
  parent recipe. A split never commits automatically.
  """

  require Logger

  alias Mise.Ingredients

  alias Mise.Recipes.{
    Duration,
    HtmlExtractor,
    IngredientParser,
    UrlGuard
  }

  @doc "Fetches and parses a recipe URL into an annotated proposal."
  def fetch(url, opts \\ []) do
    with {:ok, uri} <- UrlGuard.validate(url),
         {:ok, %{status: 200, body: body}} <- request(uri, opts),
         {:ok, proposal} <- parse(body, URI.to_string(uri)) do
      {:ok, annotate(proposal)}
    else
      {:error, reason} -> {:error, reason}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
    end
  end

  @doc "Parses HTML into a deterministic proposal. Exposed for tests and paste-in imports."
  def parse(html, url \\ nil) when is_binary(html) do
    case Floki.parse_document(html) do
      {:ok, document} ->
        {:ok, build_proposal(document, url)}

      {:error, _reason} ->
        {:error, :invalid_html}
    end
  end

  @doc """
  Builds an annotated proposal from already-read text.

  Used by cookbook-photo import after a vision adapter has read the page. The
  same ingredient parser and matcher run, so the review screen and commit path
  are identical to URL imports.
  """
  def from_text(attrs) when is_map(attrs) do
    raw = front_text_lines(field(attrs, :raw_ingredients))
    lines = Enum.map(raw, &%{raw: &1, group_name: nil})

    %{
      title: blank(field(attrs, :title)) || "Imported recipe",
      role: :entree,
      cuisine: blank(field(attrs, :cuisine)),
      chef_or_origin: nil,
      servings: positive_count(field(attrs, :servings)) || 2,
      prep_minutes: non_negative_count(field(attrs, :prep_minutes)),
      cook_minutes: non_negative_count(field(attrs, :cook_minutes)),
      active_minutes: non_negative_count(field(attrs, :prep_minutes)),
      passive_minutes: nil,
      passive_note: nil,
      instructions: blank(field(attrs, :instructions)) || "",
      image_url: nil,
      raw_ingredients: raw,
      ingredients: parse_ingredient_lines(lines),
      source_url: nil,
      components: [],
      field_sources: %{
        title: :photo,
        ingredients: :photo,
        instructions: :photo,
        prep_minutes: :photo,
        cook_minutes: :photo
      },
      warnings: []
    }
    |> annotate()
  end

  defp field(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, to_string(key))

  defp front_text_lines(lines) when is_list(lines) do
    lines
    |> Enum.map(fn line -> line |> to_string() |> String.trim() end)
    |> Enum.reject(&(&1 == ""))
  end

  defp front_text_lines(text) when is_binary(text), do: front_text_lines(String.split(text, "\n"))
  defp front_text_lines(_text), do: []

  defp positive_count(value) when is_integer(value) and value > 0, do: value
  defp positive_count(_value), do: nil

  defp non_negative_count(value) when is_integer(value) and value >= 0, do: value
  defp non_negative_count(_value), do: nil

  @doc """
  Adds ranked match candidates to a proposal's structured ingredient rows.

  This reads the catalog but writes nothing. `parse/2` stays pure so fixtures do
  not need a database.
  """
  def annotate(%{ingredients: ingredients} = proposal) when is_list(ingredients) do
    catalog = Ingredients.list_ingredients()
    conversions = Ingredients.conversions_for(Enum.map(catalog, & &1.id))

    rows = Enum.map(ingredients, &annotate_row(&1, catalog, conversions))
    %{proposal | ingredients: rows}
  end

  def annotate(proposal), do: proposal

  defp annotate_row(row, catalog, conversions) do
    candidates = Ingredients.match_candidates(row.name, ingredients: catalog)
    selected = selected_candidate(candidates)

    Map.put(row, :match, %{
      candidates: Enum.map(candidates, &candidate_summary/1),
      selected_id: selected && selected.ingredient.id,
      selected_name: selected && selected.ingredient.canonical_name,
      confidence: selected && selected.score,
      reason: selected && selected.reason,
      status: match_status(selected),
      conversions: conversions
    })
  end

  defp selected_candidate([]), do: nil

  defp selected_candidate([top | _]) do
    if top.suggested?, do: top, else: nil
  end

  defp match_status(nil), do: :new
  defp match_status(%{auto?: true}), do: :auto
  defp match_status(_candidate), do: :suggested

  defp candidate_summary(candidate) do
    %{
      ingredient_id: candidate.ingredient.id,
      name: candidate.ingredient.canonical_name,
      score: candidate.score,
      reason: candidate.reason
    }
  end

  # ---------------------------------------------------------------------------
  # Field merge
  # ---------------------------------------------------------------------------

  defp build_proposal(document, url) do
    json = json_ld_recipe(document)
    html = HtmlExtractor.extract(document)
    fields = merge_fields(json, html)

    %{
      title: fields.title,
      role: infer_role(json),
      cuisine: first_string(json && json["recipeCuisine"]),
      chef_or_origin: author_name(json && json["author"]),
      servings: parse_yield(json && json["recipeYield"], html.servings),
      prep_minutes: fields.prep_minutes,
      cook_minutes: fields.cook_minutes,
      active_minutes: fields.prep_minutes,
      passive_minutes: nil,
      passive_note: fields.passive_note,
      instructions: fields.instructions,
      image_url: image_url(json && json["image"]) || html.image_url,
      raw_ingredients: Enum.map(fields.ingredient_lines, & &1.raw),
      ingredients: parse_ingredient_lines(fields.ingredient_lines),
      source_url: url || blank(json && json["url"]),
      components: component_proposals(kernel_get(json, "recipeInstructions")),
      field_sources: fields.sources,
      warnings: Enum.uniq(fields.warnings)
    }
  end

  defp merge_fields(json, html) do
    {title, title_source, title_warnings} = merge_title(json, html)
    {ingredient_lines, ingredients_source, ingredient_warnings} = merge_ingredients(json, html)
    {instructions, instructions_source, instruction_warnings} = merge_instructions(json, html)

    {prep_minutes, prep_note, prep_source, prep_warnings} =
      merge_time(json && json["prepTime"], html.times.prep, "prep")

    {cook_minutes, _cook_note, cook_source, cook_warnings} =
      merge_time(json && json["cookTime"], html.times.cook, "cook")

    {_total_minutes, total_note, _total_source, _total_warnings} =
      merge_time(json && json["totalTime"], html.times.total, "total")

    %{
      title: title,
      ingredient_lines: ingredient_lines,
      instructions: instructions,
      prep_minutes: prep_minutes,
      cook_minutes: cook_minutes,
      passive_note: prep_note || total_note,
      sources: %{
        title: title_source,
        ingredients: ingredients_source,
        instructions: instructions_source,
        prep_minutes: prep_source,
        cook_minutes: cook_source
      },
      warnings:
        title_warnings ++
          ingredient_warnings ++
          instruction_warnings ++
          prep_warnings ++
          cook_warnings ++
          component_warnings(kernel_get(json, "recipeInstructions"))
    }
  end

  defp merge_title(json, html) do
    cond do
      title = blank(json && json["name"]) ->
        {title, :json_ld, []}

      title = blank(html.title) ->
        {title, :html, []}

      true ->
        {"Imported recipe", :missing, ["title missing"]}
    end
  end

  defp merge_ingredients(json, html) do
    json_lines =
      json
      |> kernel_get("recipeIngredient")
      |> ingredient_lines()
      |> Enum.map(&%{raw: &1, group_name: nil})

    html_lines = html.ingredients

    cond do
      json_lines != [] ->
        {json_lines, :json_ld, []}

      html_lines != [] ->
        {html_lines, :html, ["ingredients read from the HTML fallback"]}

      true ->
        {[], :missing, ["ingredients missing"]}
    end
  end

  defp merge_instructions(json, html) do
    json_text = instructions_text(kernel_get(json, "recipeInstructions"))
    html_text = html.instructions

    cond do
      json_text != "" ->
        {json_text, :json_ld, []}

      html_text != "" ->
        {html_text, :html, ["instructions read from the HTML fallback"]}

      true ->
        {"", :missing, ["instructions missing"]}
    end
  end

  # ---------------------------------------------------------------------------
  # JSON-LD
  # ---------------------------------------------------------------------------

  defp json_ld_recipe(document) do
    document
    |> Floki.find(~s(script[type="application/ld+json"]))
    |> Enum.flat_map(fn script -> script |> Floki.text(js: true) |> decode_json() end)
    |> Enum.flat_map(&candidates/1)
    |> Enum.find(&recipe_node?/1)
  end

  defp decode_json(text) do
    text = String.trim(text)

    case Jason.decode(text) do
      {:ok, value} -> [value]
      {:error, _} -> []
    end
  end

  defp candidates(nodes) when is_list(nodes), do: Enum.flat_map(nodes, &candidates/1)
  defp candidates(%{"@graph" => graph}) when is_list(graph), do: candidates(graph)
  defp candidates(%{} = node), do: [node]
  defp candidates(_), do: []

  defp recipe_node?(%{"@type" => types}), do: "Recipe" in List.wrap(types)
  defp recipe_node?(_), do: false

  @role_categories %{
    "dessert" => :dessert,
    "breakfast" => :breakfast,
    "bread" => :bread,
    "drink" => :drink,
    "beverage" => :drink,
    "sauce" => :sauce,
    "side" => :side,
    "snack" => :snack
  }

  defp infer_role(nil), do: :entree

  defp infer_role(node) do
    node["recipeCategory"]
    |> List.wrap()
    |> Enum.map(&(&1 |> to_string() |> String.downcase()))
    |> Enum.find_value(:entree, &Map.get(@role_categories, &1))
  end

  defp ingredient_lines(value) do
    value
    |> List.wrap()
    |> Enum.flat_map(fn
      line when is_binary(line) -> [String.trim(line)]
      _ -> []
    end)
    |> Enum.reject(&(&1 == ""))
  end

  defp instructions_text(value) do
    value
    |> instruction_blocks()
    |> Enum.map_join("\n\n", & &1)
  end

  defp instruction_blocks(value) when is_binary(value), do: [String.trim(value)]

  defp instruction_blocks(value) when is_list(value) do
    value
    |> Enum.flat_map(&instruction_blocks/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp instruction_blocks(%{} = node) do
    type = node["@type"] |> List.wrap() |> List.first()

    if type == "HowToSection" do
      title = node["name"] |> blank() |> strip_colon()
      steps = instruction_blocks(node["itemListElement"] || [])
      if title, do: ["#{title}:\n#{Enum.join(steps, "\n")}"], else: steps
    else
      text = blank(node["text"]) || blank(node["name"])
      if text, do: [text], else: []
    end
  end

  defp instruction_blocks(_), do: []

  defp component_proposals(nil), do: []

  defp component_proposals(instructions) do
    instructions
    |> List.wrap()
    |> Enum.filter(&section_with_ingredients?/1)
    |> Enum.map(fn section ->
      %{
        title: blank(section["name"]) || "Component",
        role: :component,
        instructions: instruction_blocks(section["itemListElement"]) |> Enum.join("\n\n"),
        raw_ingredients: ingredient_lines(section["recipeIngredient"])
      }
    end)
  end

  defp section_with_ingredients?(%{"@type" => types} = section) do
    "HowToSection" in List.wrap(types) and ingredient_lines(section["recipeIngredient"]) != []
  end

  defp section_with_ingredients?(_), do: false

  defp component_warnings(nil), do: []

  defp component_warnings(instructions) do
    sections =
      instructions
      |> List.wrap()
      |> Enum.filter(fn section ->
        is_map(section) and "HowToSection" in List.wrap(section["@type"])
      end)

    if length(sections) >= 2 and component_proposals(instructions) == [] do
      ["section headings kept inline; no component split detected"]
    else
      []
    end
  end

  defp parse_yield(nil, fallback), do: fallback

  defp parse_yield(value, _fallback) when is_integer(value) and value > 0, do: value

  defp parse_yield(value, fallback) when is_binary(value) do
    case Regex.run(~r/\d+/, value) do
      [digits] -> String.to_integer(digits)
      _ -> fallback
    end
  end

  defp parse_yield(value, fallback) when is_list(value),
    do: parse_yield(List.first(value), fallback)

  defp parse_yield(_value, fallback), do: fallback

  defp image_url(value) when is_binary(value), do: value
  defp image_url(%{"url" => url}) when is_binary(url), do: url
  defp image_url([first | _]), do: image_url(first)
  defp image_url(_), do: nil

  defp author_name(%{"name" => name}), do: blank(name)
  defp author_name([first | _]), do: author_name(first)
  defp author_name(name) when is_binary(name), do: blank(name)
  defp author_name(_), do: nil

  defp first_string(value) when is_binary(value), do: blank(value)
  defp first_string([first | _]), do: first_string(first)
  defp first_string(_), do: nil

  # ---------------------------------------------------------------------------
  # Times
  # ---------------------------------------------------------------------------

  defp merge_time(json_value, html_value, label) do
    json_text = blank(json_value)
    json_parsed = Duration.parse(json_text)

    cond do
      json_parsed.minutes ->
        {json_parsed.minutes, json_parsed.note, :json_ld, []}

      html = blank(html_value) ->
        parsed = Duration.parse(html)

        if parsed.minutes do
          {parsed.minutes, parsed.note, :html, []}
        else
          {nil, nil, :missing, ["unresolved #{label} time: #{html}"]}
        end

      json_text ->
        warning = json_parsed.warning || "unresolved #{label} time: #{json_text}"
        {nil, nil, :missing, [warning]}

      true ->
        {nil, nil, :missing, ["#{label} time missing"]}
    end
  end

  # ---------------------------------------------------------------------------
  # Ingredient rows
  # ---------------------------------------------------------------------------

  defp parse_ingredient_lines(lines) do
    lines
    |> Enum.map(fn %{raw: raw, group_name: group} ->
      parsed = IngredientParser.parse(raw)
      %{parsed | group_name: group || parsed.group_name}
    end)
  end

  # ---------------------------------------------------------------------------
  # Fetch + helpers
  # ---------------------------------------------------------------------------

  defp request(uri, opts, hops \\ 3) do
    req_options =
      [
        receive_timeout: 10_000,
        retry: false,
        redirect: false,
        headers: [{"user-agent", "MiseRecipeImporter/1.0 (+self-hosted)"}]
      ] ++
        Application.get_env(:mise, :recipe_importer_req_options, []) ++
        Keyword.get(opts, :req_options, [])

    case Req.get(URI.to_string(uri), req_options) do
      {:ok, %{status: status} = response} when status in [301, 302, 303, 307, 308] ->
        follow_redirect(uri, response, opts, hops)

      other ->
        other
    end
  rescue
    exception ->
      Logger.warning("Recipe import request failed: #{Exception.message(exception)}")
      {:error, :request_failed}
  end

  # Redirects are followed manually so every hop passes the SSRF guard.
  defp follow_redirect(_uri, _response, _opts, 0), do: {:error, :too_many_redirects}

  defp follow_redirect(uri, response, opts, hops) do
    case response |> Req.Response.get_header("location") |> List.first() do
      nil ->
        {:error, :invalid_redirect}

      location ->
        next_uri =
          try do
            URI.merge(uri, location)
          rescue
            ArgumentError -> nil
          end

        case next_uri && UrlGuard.validate(URI.to_string(next_uri)) do
          {:ok, safe_uri} -> request(safe_uri, opts, hops - 1)
          _ -> {:error, :private_host}
        end
    end
  end

  defp kernel_get(nil, _key), do: nil
  defp kernel_get(map, key), do: Map.get(map, key)

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(value) when is_binary(value), do: String.trim(value)
  defp blank(_), do: nil

  defp strip_colon(nil), do: nil
  defp strip_colon(value), do: value |> String.trim() |> String.trim_trailing(":")

  @doc "Splits a raw ingredient line into structured fields."
  defdelegate parse_ingredient(raw), to: IngredientParser, as: :parse
end
