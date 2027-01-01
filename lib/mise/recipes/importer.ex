defmodule Mise.Recipes.Importer do
  @moduledoc """
  Recipe URL import: schema.org JSON-LD merged field by field with an HTML
  fallback.

  `fetch_many/2` and `parse_many/2` return a list of **proposal** maps; nothing
  is written. JSON-LD is input, not an all-or-nothing answer: a `Recipe` node
  that omits ingredients, instructions, or times falls back per field, and every
  field records where it came from. `fetch/2` and `parse/2` keep returning the
  first proposal for the single-recipe path. The review screen calls
  `Mise.Recipes.commit_import/3` or `commit_import_many/3` after the user
  corrects and selects recipes.

  Multiple Recipe nodes are collected from JSON-LD arrays and `@graph`. Pages
  that render several recipes in one HTML ingredients/directions pair are split
  deterministically by repeated recipe-title headings; pages without a reliable
  split stay one proposal with the existing warnings.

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
    Instructions,
    Tagging,
    UrlGuard
  }

  alias Mise.Text

  @doc "Fetches and parses a recipe URL into an annotated proposal list."
  def fetch_many(url, opts \\ []) do
    with {:ok, uri} <- UrlGuard.validate(url),
         {:ok, %{status: 200, body: body}} <- request(uri, opts),
         {:ok, proposals} <- parse_many(body, URI.to_string(uri)) do
      {:ok, Enum.map(proposals, &annotate/1)}
    else
      {:error, reason} -> {:error, reason}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
    end
  end

  @doc "Fetches and parses a recipe URL into an annotated single proposal."
  def fetch(url, opts \\ []) do
    case fetch_many(url, opts) do
      {:ok, [proposal | _rest]} -> {:ok, proposal}
      {:ok, []} -> {:error, :no_recipe}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Parses HTML into deterministic proposals. Exposed for tests and paste-in imports.
  """
  def parse_many(html, url \\ nil) when is_binary(html) do
    case Floki.parse_document(html) do
      {:ok, document} ->
        proposals =
          document
          |> build_proposals(url)
          |> Enum.map(&Text.decode_value/1)
          |> Enum.map(&tag_proposal/1)

        {:ok, proposals}

      {:error, _reason} ->
        {:error, :invalid_html}
    end
  end

  @doc "Parses HTML into the first deterministic proposal for the single-recipe path."
  def parse(html, url \\ nil) when is_binary(html) do
    case parse_many(html, url) do
      {:ok, [proposal | _rest]} -> {:ok, proposal}
      {:ok, []} -> {:error, :no_recipe}
      {:error, reason} -> {:error, reason}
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
      notes:
        Instructions.normalize_text(
          blank(field(attrs, :notes)) || blank(field(attrs, :description))
        ),
      servings: positive_count(field(attrs, :servings)) || 2,
      prep_minutes: non_negative_count(field(attrs, :prep_minutes)),
      cook_minutes: non_negative_count(field(attrs, :cook_minutes)),
      active_minutes: non_negative_count(field(attrs, :prep_minutes)),
      passive_minutes: nil,
      passive_note: nil,
      instructions: Instructions.normalize_text(blank(field(attrs, :instructions)) || "") || "",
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
    |> Text.decode_value()
    |> tag_proposal()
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

  defp tag_proposal(proposal) do
    tags = Tagging.infer(proposal)
    role = proposal[:role] || :entree
    meal = Tagging.meal_tags(role)

    baseline =
      %{
        cuisine: proposal[:cuisine] || tags[:cuisine],
        main_protein: tags[:main_protein],
        skill_level: tags[:skill_level],
        role: role
      }
      |> Map.merge(meal)

    proposal
    |> Map.put(:cuisine, proposal[:cuisine] || tags[:cuisine])
    |> Map.put(:main_protein, tags[:main_protein])
    |> Map.put(:skill_level, tags[:skill_level])
    |> Map.merge(meal)
    |> Map.put(:tag_baseline, baseline)
    |> Map.put(:manual_tags, List.wrap(proposal[:manual_tags]))
  end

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

  defp build_proposals(document, url) do
    json_nodes = json_ld_recipes(document)
    html_blocks = HtmlExtractor.extract_many(document)

    proposals =
      cond do
        json_nodes == [] ->
          Enum.map(html_blocks, &build_proposal(nil, &1, url))

        match?([_, _ | _], json_nodes) ->
          multi_json_proposals(json_nodes, html_blocks, url)

        true ->
          [node] = json_nodes
          single_json_proposals(node, html_blocks, url)
      end

    Enum.reject(proposals, &empty_proposal?/1)
  end

  defp multi_json_proposals(json_nodes, html_blocks, url) do
    proposals =
      Enum.map(json_nodes, fn node ->
        html = matching_html_block(html_blocks, node) || empty_html()
        build_proposal(node, html, url)
      end)

    proposals ++ extra_html_proposals(json_nodes, html_blocks, url)
  end

  defp extra_html_proposals(json_nodes, html_blocks, url) do
    if length(html_blocks) > 1 do
      matched_titles = MapSet.new(json_nodes, &title_key(&1["name"]))

      html_blocks
      |> Enum.reject(fn html -> MapSet.member?(matched_titles, title_key(html.title)) end)
      |> Enum.map(&build_proposal(nil, &1, url))
    else
      []
    end
  end

  defp single_json_proposals(node, [], url), do: [build_proposal(node, empty_html(), url)]
  defp single_json_proposals(node, [html], url), do: [build_proposal(node, html, url)]

  defp single_json_proposals(node, html_blocks, url) do
    Enum.map(html_blocks, fn html ->
      if title_match?(node["name"], html.title) do
        build_proposal(node, html, url)
      else
        build_proposal(nil, html, url) |> apply_page_metadata(node)
      end
    end)
  end

  defp empty_proposal?(proposal) do
    proposal.title in [nil, "Imported recipe"] and proposal.raw_ingredients == [] and
      proposal.instructions in [nil, ""] and is_nil(proposal.image_url) and
      proposal.components == []
  end

  defp build_proposal(json, html, url) do
    fields = merge_fields(json, html)

    %{
      title: fields.title,
      role: infer_role(json),
      cuisine: first_string(json && json["recipeCuisine"]),
      chef_or_origin: author_name(json && json["author"]),
      notes: Instructions.normalize_text(fields.description),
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

  defp matching_html_block(html_blocks, node) do
    Enum.find(html_blocks, fn html -> title_match?(node["name"], html.title) end)
  end

  defp title_match?(json_title, html_title) do
    key = title_key(json_title)
    key != nil and key == title_key(html_title)
  end

  defp title_key(nil), do: nil

  defp title_key(title) do
    title
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
    |> then(fn key -> if key == "", do: nil, else: key end)
  end

  defp apply_page_metadata(proposal, node) do
    %{
      proposal
      | role: if(proposal.role == :entree, do: infer_role(node), else: proposal.role),
        cuisine: proposal.cuisine || first_string(node["recipeCuisine"]),
        chef_or_origin: proposal.chef_or_origin || author_name(node["author"]),
        image_url: proposal.image_url || image_url(node["image"])
    }
  end

  defp empty_html do
    %{
      title: nil,
      description: nil,
      ingredients: [],
      instructions: "",
      servings: 2,
      image_url: nil,
      times: %{prep: nil, cook: nil, total: nil}
    }
  end

  defp normalize_inline(text) do
    text
    |> to_string()
    |> String.replace(~r/[\r\n\t]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp merge_fields(json, html) do
    {title, title_source, title_warnings} = merge_title(json, html)
    {ingredient_lines, ingredients_source, ingredient_warnings} = merge_ingredients(json, html)
    {instructions, instructions_source, instruction_warnings} = merge_instructions(json, html)
    description = merge_description(json, html)

    {prep_minutes, prep_note, prep_source, prep_warnings} =
      merge_time(json && json["prepTime"], html.times.prep, "prep")

    {cook_minutes, _cook_note, cook_source, cook_warnings} =
      merge_time(json && json["cookTime"], html.times.cook, "cook")

    {_total_minutes, total_note, _total_source, _total_warnings} =
      merge_time(json && json["totalTime"], html.times.total, "total")

    %{
      title: title,
      description: description,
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
    html_text = Instructions.normalize_text(html.instructions) || ""

    cond do
      json_text != "" ->
        {json_text, :json_ld, []}

      html_text != "" ->
        {html_text, :html, ["instructions read from the HTML fallback"]}

      true ->
        {"", :missing, ["instructions missing"]}
    end
  end

  defp merge_description(json, html) do
    blank(json && json["description"]) || blank(html.description)
  end

  # ---------------------------------------------------------------------------
  # JSON-LD
  # ---------------------------------------------------------------------------

  defp json_ld_recipes(document) do
    document
    |> Floki.find(~s(script[type="application/ld+json"]))
    |> Enum.flat_map(fn script -> script |> Floki.text(js: true) |> decode_json() end)
    |> Enum.flat_map(&candidates/1)
    |> Enum.filter(&recipe_node?/1)
    |> Enum.uniq()
  end

  defp decode_json(text) do
    text = String.trim(text)

    case Jason.decode(text) do
      {:ok, value} ->
        [value]

      {:error, _reason} ->
        case Jason.decode(escape_control_characters(text)) do
          {:ok, value} -> [value]
          {:error, _reason} -> []
        end
    end
  end

  defp escape_control_characters(text), do: do_escape_controls(text, false, false, [])

  defp do_escape_controls(<<>>, _in_string, _escaped, acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp do_escape_controls(<<char::utf8, rest::binary>>, in_string, escaped, acc) do
    cond do
      escaped ->
        do_escape_controls(rest, in_string, false, [<<char::utf8>> | acc])

      in_string and char == ?\\ ->
        do_escape_controls(rest, in_string, true, ["\\" | acc])

      char == ?" ->
        do_escape_controls(rest, not in_string, false, [~s(") | acc])

      in_string and char < 0x20 ->
        do_escape_controls(rest, true, false, [control_escape(char) | acc])

      true ->
        do_escape_controls(rest, in_string, false, [<<char::utf8>> | acc])
    end
  end

  defp control_escape(char) do
    case char do
      ?\n -> "\\n"
      ?\r -> "\\r"
      ?\t -> "\\t"
      ?\b -> "\\b"
      ?\f -> "\\f"
      other -> "\\u" <> String.pad_leading(Integer.to_string(other, 16), 4, "0")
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
      line when is_binary(line) -> [normalize_inline(line)]
      _ -> []
    end)
    |> Enum.reject(&(&1 == ""))
  end

  defp instructions_text(value) do
    value
    |> instruction_blocks()
    |> Enum.map(&Instructions.normalize_text/1)
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp instruction_blocks(value) when is_binary(value), do: [value]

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
