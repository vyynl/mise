defmodule Mise.Recipes.Slug do
  @moduledoc "URL-safe recipe slugs. Uniqueness is enforced by the context/index."

  def slugify(title) when is_binary(title) do
    base =
      title
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 80)

    if base == "", do: "recipe", else: base
  end

  def slugify(_), do: "recipe"

  def with_suffix(base), do: "#{base}-#{random_suffix()}"

  defp random_suffix, do: :crypto.strong_rand_bytes(3) |> Base.url_encode64(padding: false)
end
