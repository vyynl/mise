defmodule Mise.Cookbooks.CookbookRecipe do
  @moduledoc "Membership of one recipe in a cookbook and optional chapter."

  use Ecto.Schema
  import Ecto.Changeset

  schema "cookbook_recipes" do
    field :position, :integer, default: 0

    belongs_to :cookbook, Mise.Cookbooks.Cookbook
    belongs_to :chapter, Mise.Cookbooks.Chapter
    belongs_to :recipe, Mise.Recipes.Recipe

    timestamps(type: :utc_datetime)
  end

  def changeset(membership, attrs) do
    membership
    |> cast(attrs, [:cookbook_id, :chapter_id, :recipe_id, :position])
    |> validate_required([:cookbook_id, :recipe_id, :position])
    |> unique_constraint([:cookbook_id, :recipe_id])
    |> foreign_key_constraint(:cookbook_id)
    |> foreign_key_constraint(:chapter_id)
    |> foreign_key_constraint(:recipe_id)
  end
end
