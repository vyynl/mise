defmodule MiseWeb.Public.RecipeController do
  @moduledoc """
  Unauthenticated recipe page. Read-only: the route only accepts GET, and no
  action writes regardless of cookies.

  The page embeds schema.org JSON-LD so Built With Science (and other
  importers) can consume it by URL.
  """

  use MiseWeb, :controller

  alias Mise.Recipes
  alias Mise.Recipes.{IngredientSummary, Instructions, JsonLd}

  def show(conn, %{"slug" => slug}) do
    case Recipes.get_recipe_by_slug(slug) do
      nil ->
        conn
        |> put_status(:not_found)
        |> render(:not_found)

      recipe ->
        recipe = Recipes.preload_recipe(recipe)
        json_ld = recipe |> Recipes.json_ld(MiseWeb.Endpoint.url()) |> JsonLd.script()
        ingredients = Recipes.core_ingredients(recipe)

        render(conn, :show,
          recipe: recipe,
          json_ld: json_ld,
          ingredients: ingredients,
          ingredient_summary: IngredientSummary.summarize(ingredients),
          sections: Instructions.sections(recipe.instructions, ingredients),
          components: Recipes.components(recipe),
          recommendations: Recipes.recommendations(recipe),
          parent: Recipes.parent(recipe)
        )
    end
  end
end
