defmodule Mise.Recipes.Importer do
  @moduledoc """
  Recipe URL import: schema.org JSON-LD first, readability/Floki fallback.

  `fetch/2` returns a **proposal** map; nothing is written. The confirmation
  screen calls `Mise.Recipes.commit_import/3` after the user reviews (and
  optionally accepts) a component split.

  Decomposition is deliberately conservative: a split is only proposed when the
  JSON-LD has two or more named `HowToSection`s. Ingredient assignment across
  components is left to the user, and a split never commits automatically.
  """

  require Logger

  alias Mise.Recipes.{IngredientParser, UrlGuard}

  @doc "Fetches and parses a recipe URL into a proposal."
  def fetch(url, opts \\ []) do
    with {:ok, uri} <- UrlGuard.validate(url),
         {:ok, %{status: 200, body: body}} <- request(uri, opts),
         {:ok, proposal} <- parse(body, URI.to_string(uri)) do
      {:ok, proposal}
    else
      {:error, reason} -> {:error, reason}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
    end
  end

  @doc "Parses HTML into a proposal. Exposed for tests and paste-in imports."
  def parse(html, url \\ nil) when is_binary(html) do
    case Floki.parse_document(html) do
      {:ok, document} ->
        case json_ld_recipe(document) do
          nil ->
            {:ok, fallback_proposal(document, url)}

          recipe ->
            {:ok, proposal_from_json_ld(recipe, url)}
        end

      {:error, _reason} ->
        {:error, :invalid_html}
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

  defp recipe_node?(%{"@type" => types}) do
    "Recipe" in List.wrap(types)
  end

  defp recipe_node?(_), do: false

  defp proposal_from_json_ld(node, url) do
    instructions = node["recipeInstructions"]

    %{
      title: blank(node["name"]) || "Imported recipe",
      role: infer_role(node),
      cuisine: first_string(node["recipeCuisine"]),
      chef_or_origin: author_name(node["author"]),
      servings: parse_yield(node["recipeYield"]),
      prep_minutes: duration_minutes(node["prepTime"]),
      cook_minutes: duration_minutes(node["cookTime"]),
      active_minutes: duration_minutes(node["prepTime"]),
      instructions: instructions_text(instructions),
      image_url: image_url(node["image"]),
      raw_ingredients: ingredient_lines(node["recipeIngredient"]),
      source_url: url || blank(node["url"]),
      components: component_proposals(instructions),
      warnings: []
    }
  end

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
      title = blank(node["name"])
      steps = instruction_blocks(node["itemListElement"] || [])
      if title, do: ["#{title}\n#{Enum.join(steps, "\n")}"], else: steps
    else
      text = blank(node["text"]) || blank(node["name"])
      if text, do: [text], else: []
    end
  end

  defp instruction_blocks(_), do: []

  defp component_proposals(instructions) do
    sections =
      instructions
      |> List.wrap()
      |> Enum.filter(&(is_map(&1) and section?(&1)))

    if length(sections) >= 2 do
      Enum.map(sections, fn section ->
        %{
          title: blank(section["name"]) || "Component",
          role: :component,
          instructions: instruction_blocks(section["itemListElement"]) |> Enum.join("\n\n"),
          raw_ingredients: []
        }
      end)
    else
      []
    end
  end

  defp section?(%{"@type" => types}), do: "HowToSection" in List.wrap(types)
  defp section?(_), do: false

  defp parse_yield(nil), do: 2

  defp parse_yield(value) when is_integer(value) and value > 0, do: value

  defp parse_yield(value) when is_binary(value) do
    case Regex.run(~r/\d+/, value) do
      [digits] -> String.to_integer(digits)
      _ -> 2
    end
  end

  defp parse_yield(value) when is_list(value), do: parse_yield(List.first(value))
  defp parse_yield(_), do: 2

  defp duration_minutes(nil), do: nil

  defp duration_minutes(value) when is_integer(value), do: value

  defp duration_minutes(value) when is_binary(value) do
    case Regex.run(~r/^P(?:\d+D)?T(?:(\d+)H)?(?:(\d+)M)?/i, value) do
      [_, hours, minutes] ->
        to_int(hours) * 60 + to_int(minutes)

      [_, hours] ->
        to_int(hours) * 60

      _ ->
        nil
    end
  end

  defp duration_minutes(_), do: nil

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
  # Fallback (no JSON-LD)
  # ---------------------------------------------------------------------------

  defp fallback_proposal(document, url) do
    ingredients =
      ["[itemprop=recipeIngredient]", "[class*=ingredient] li", "[id*=ingredient] li"]
      |> Enum.flat_map(&Floki.find(document, &1))
      |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    instructions =
      [
        "[itemprop=recipeInstructions]",
        "[class*=instruction]",
        "[class*=method]",
        "[class*=direction]"
      ]
      |> Enum.flat_map(&Floki.find(document, &1))
      |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    %{
      title: fallback_title(document),
      role: :entree,
      cuisine: nil,
      chef_or_origin: nil,
      servings: 2,
      prep_minutes: nil,
      cook_minutes: nil,
      instructions: instructions,
      image_url: fallback_image(document),
      raw_ingredients: ingredients,
      source_url: url,
      components: [],
      warnings: [
        "No schema.org recipe data found; parsed with heuristics. Review every field."
      ]
    }
  end

  defp fallback_title(document) do
    ["h1", "title"]
    |> Enum.find_value(fn selector ->
      case Floki.find(document, selector) |> Floki.text() |> String.trim() do
        "" -> nil
        title -> title
      end
    end)
    |> Kernel.||("Imported recipe")
  end

  defp fallback_image(document) do
    case Floki.find(document, "meta[property='og:image']") do
      [element | _] -> Floki.attribute(element, "content") |> List.first()
      _ -> nil
    end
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

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(value) when is_binary(value), do: String.trim(value)
  defp blank(_), do: nil

  defp to_int(nil), do: 0

  defp to_int(value) do
    case Integer.parse(to_string(value)) do
      {int, _} -> int
      :error -> 0
    end
  end

  @doc "Splits a raw ingredient line into structured fields."
  defdelegate parse_ingredient(raw), to: IngredientParser, as: :parse
end
