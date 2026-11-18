defmodule Mise.Recipes.JsonLd do
  @moduledoc """
  schema.org `Recipe` JSON-LD for public recipe pages.

  Contract (also documented in `docs/API.md`):

    * `recipeIngredient` contains the recipe's core ingredient lines plus the
      **titles** of `component_of` children.
    * `pairing` / `served_with` / `substitute` links never appear here, so a
      Built With Science import picks up only the dish itself.
  """

  alias Mise.Recipes.Recipe

  @doc """
  Builds the JSON-LD map. `component_titles` are the composite's child recipe
  titles (passed in by the context so this module stays pure).
  """
  def for_recipe(%Recipe{} = recipe, base_url, component_titles \\ []) do
    %{
      "@context" => "https://schema.org",
      "@type" => "Recipe",
      "name" => recipe.title,
      "recipeIngredient" => ingredient_lines(recipe, component_titles),
      "recipeInstructions" => instruction_steps(recipe.instructions),
      "recipeYield" => yield(recipe),
      "totalTime" => duration(total_minutes(recipe)),
      "prepTime" => duration(recipe.prep_minutes),
      "cookTime" => duration(recipe.cook_minutes),
      "image" => recipe.image_url,
      "author" => author(recipe),
      "cuisine" => recipe.cuisine,
      "url" => url(recipe, base_url)
    }
    |> compact()
  end

  @doc "Serializes JSON-LD for a `<script>` tag, escaping `</script>` sequences."
  def script(%{} = data) do
    data
    |> Jason.encode!()
    |> String.replace("</", "<\\/")
    |> String.replace("\u2028", "\\u2028")
    |> String.replace("\u2029", "\\u2029")
  end

  defp ingredient_lines(%Recipe{} = recipe, component_titles) do
    core =
      case recipe.recipe_ingredients do
        %Ecto.Association.NotLoaded{} -> recipe.raw_ingredients || []
        ingredients -> Enum.map(ingredients, & &1.raw_text)
      end

    core ++ component_titles
  end

  defp instruction_steps(nil), do: []

  defp instruction_steps(text) when is_binary(text) do
    text
    |> String.split(~r/\n\s*\n/, trim: true)
    |> Enum.map(fn step ->
      %{"@type" => "HowToStep", "text" => String.trim(step)}
    end)
  end

  defp yield(%Recipe{servings: servings}) when is_integer(servings) and servings > 0,
    do: "#{servings} servings"

  defp yield(_recipe), do: nil

  defp author(%Recipe{chef_or_origin: name}) when is_binary(name) and name != "" do
    %{"@type" => "Person", "name" => name}
  end

  defp author(_recipe), do: nil

  defp total_minutes(%Recipe{prep_minutes: prep, cook_minutes: cook}) do
    case [prep, cook] |> Enum.reject(&is_nil/1) do
      [] -> nil
      values -> Enum.sum(values)
    end
  end

  defp duration(nil), do: nil
  defp duration(0), do: "PT0M"

  defp duration(minutes) when is_integer(minutes) and minutes > 0 do
    hours = div(minutes, 60)
    remaining = rem(minutes, 60)

    "PT" <>
      if(hours > 0, do: "#{hours}H", else: "") <>
      if(remaining > 0, do: "#{remaining}M", else: "")
  end

  defp url(%Recipe{slug: slug}, base_url) when is_binary(base_url) and is_binary(slug) do
    String.trim_trailing(base_url, "/") <> "/r/" <> slug
  end

  defp url(_recipe, _base_url), do: nil

  defp compact(map) do
    Map.reject(map, fn {_key, value} -> is_nil(value) or value == "" end)
  end
end
