defmodule Mise.Cookbooks.Chapter do
  @moduledoc "A named, ordered chapter inside a cookbook."

  use Ecto.Schema
  import Ecto.Changeset

  schema "cookbook_chapters" do
    field :title, :string
    field :description, :string
    field :position, :integer, default: 0

    belongs_to :cookbook, Mise.Cookbooks.Cookbook
    has_many :cookbook_recipes, Mise.Cookbooks.CookbookRecipe

    timestamps(type: :utc_datetime)
  end

  def changeset(chapter, attrs) do
    chapter
    |> cast(attrs, [:cookbook_id, :title, :description, :position])
    |> validate_required([:cookbook_id, :title, :position])
    |> validate_length(:title, min: 1, max: 200)
    |> validate_length(:description, max: 4000)
    |> foreign_key_constraint(:cookbook_id)
  end
end
