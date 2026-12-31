defmodule Mise.Cookbooks.Cookbook do
  @moduledoc "A named household cookbook that can be organized into chapters."

  use Ecto.Schema
  import Ecto.Changeset

  schema "cookbooks" do
    field :title, :string
    field :slug, :string
    field :author, :string
    field :description, :string
    field :image_url, :string
    field :public, :boolean, default: false
    field :auto_tags, :map

    has_many :chapters, Mise.Cookbooks.Chapter, preload_order: [asc: :position, asc: :id]
    has_many :cookbook_recipes, Mise.Cookbooks.CookbookRecipe

    timestamps(type: :utc_datetime)
  end

  def changeset(cookbook, attrs) do
    cookbook
    |> cast(attrs, [:title, :slug, :author, :description, :image_url, :public, :auto_tags])
    |> validate_required([:title, :slug, :public])
    |> validate_length(:title, min: 1, max: 200)
    |> validate_length(:author, max: 200)
    |> validate_length(:description, max: 4000)
    |> validate_length(:image_url, max: 500)
    |> unique_constraint(:slug)
  end
end
