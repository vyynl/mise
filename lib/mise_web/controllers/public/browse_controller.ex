defmodule MiseWeb.Public.BrowseController do
  @moduledoc "Unauthenticated, read-only recipe catalog."

  use MiseWeb, :controller

  alias Mise.Recipes

  def index(conn, params) do
    filters = %{
      query: params["q"] || "",
      cuisine: params["cuisine"] || "",
      role: params["role"] || ""
    }

    recipes =
      Recipes.list_public_recipes(
        query: filters.query,
        cuisine: filters.cuisine,
        role: filters.role
      )

    render(conn, :index, recipes: recipes, filters: filters, cuisines: Recipes.list_cuisines())
  end
end
