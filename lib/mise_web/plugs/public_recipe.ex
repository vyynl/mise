defmodule MiseWeb.Plugs.PublicRecipe do
  @moduledoc """
  Returns a 404 for an unknown public recipe slug before the LiveView mounts.

  The public recipe route stays GET-only and read-only; this plug only guards
  the lookup so missing slugs do not render an empty cook screen.
  """

  import Plug.Conn

  alias Mise.Recipes

  def init(opts), do: opts

  def call(conn, _opts) do
    case conn.path_params do
      %{"slug" => slug} ->
        if Recipes.get_recipe_by_slug(slug) do
          conn
        else
          conn
          |> put_resp_content_type("text/html")
          |> send_resp(:not_found, not_found_html())
          |> halt()
        end

      _other ->
        conn
    end
  end

  defp not_found_html do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head><meta charset="utf-8"/><title>Not Found</title></head>
      <body>
        <h1>Recipe not found</h1>
        <p><a href="/recipes">Browse recipes</a></p>
      </body>
    </html>
    """
  end
end
