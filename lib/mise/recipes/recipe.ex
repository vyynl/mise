defmodule Mise.Recipes.Recipe do
  @moduledoc """
  A recipe, its structured ingredient lines, and the composition graph.

  `raw_ingredients` preserves the imported text verbatim; `recipe_ingredients`
  is the structured projection the planner and shopping list use. Every recipe
  has a public URL at `/r/:slug`; `public` only controls whether it appears in
  the unauthenticated `/browse` catalog.

  ## Weight model

  `cooked_weight_per_serving_g` is a manual override. Otherwise a cooked weight
  is derived from `raw_weight_per_serving_g * yield_multiplier_cooked`. When
  neither is available the weight is `:unknown` — never guessed.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Recipes.StringList

  @roles [:entree, :side, :snack, :breakfast, :dessert, :sauce, :bread, :drink, :component]

  schema "recipes" do
    field :slug, :string
    field :title, :string
    field :role, Ecto.Enum, values: @roles, default: :entree
    field :source_url, :string
    field :cuisine, :string
    field :chef_or_origin, :string
    field :servings, :integer, default: 2
    field :prep_minutes, :integer
    field :cook_minutes, :integer
    field :instructions, :string
    field :image_url, :string
    field :notes, :string
    field :raw_ingredients, StringList, default: []
    field :yield_multiplier_cooked, :decimal
    field :cooked_weight_per_serving_g, :decimal
    field :raw_weight_per_serving_g, :decimal
    field :public, :boolean, default: false
    field :created_by, :integer

    belongs_to :creator, Mise.Accounts.User, foreign_key: :created_by, define_field: false
    belongs_to :parent_recipe, __MODULE__

    has_many :recipe_ingredients, Mise.Recipes.RecipeIngredient,
      foreign_key: :recipe_id,
      preload_order: [asc: :display_order]

    timestamps(type: :utc_datetime)
  end

  def changeset(recipe, attrs) do
    recipe
    |> cast(attrs, [
      :slug,
      :title,
      :role,
      :source_url,
      :cuisine,
      :chef_or_origin,
      :servings,
      :prep_minutes,
      :cook_minutes,
      :instructions,
      :image_url,
      :notes,
      :parent_recipe_id,
      :raw_ingredients,
      :yield_multiplier_cooked,
      :cooked_weight_per_serving_g,
      :raw_weight_per_serving_g,
      :public,
      :created_by
    ])
    |> validate_required([:title, :role, :servings])
    |> validate_length(:title, min: 1, max: 200)
    |> validate_length(:slug, max: 100)
    |> validate_number(:servings, greater_than: 0)
    |> validate_number(:prep_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:cook_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:yield_multiplier_cooked, greater_than: 0)
    |> validate_number(:cooked_weight_per_serving_g, greater_than: 0)
    |> validate_number(:raw_weight_per_serving_g, greater_than: 0)
    |> unique_constraint(:slug)
  end

  @doc "Roles a slot may accept. `component` and `sauce` never fill a slot alone."
  def slot_roles(:breakfast), do: [:breakfast, :bread, :drink, :side]
  def slot_roles(:lunch), do: [:entree, :side, :sauce, :snack]
  def slot_roles(:dinner), do: [:entree, :side, :sauce]
  def slot_roles(_), do: [:entree]

  def slot_compatible?(role, slot_type), do: role in slot_roles(slot_type)

  @doc """
  Cooked weight per serving.

  Returns `{:ok, grams}` when known (override wins), otherwise `:unknown`.
  """
  def cooked_weight_per_serving(%__MODULE__{cooked_weight_per_serving_g: grams})
      when not is_nil(grams),
      do: {:ok, grams}

  def cooked_weight_per_serving(%__MODULE__{} = recipe) do
    with raw when not is_nil(raw) <- raw_weight_per_serving(recipe),
         multiplier when not is_nil(multiplier) <- recipe.yield_multiplier_cooked do
      {:ok, Decimal.mult(raw, multiplier) |> Decimal.round(0)}
    else
      _ -> :unknown
    end
  end

  def raw_weight_per_serving(%__MODULE__{raw_weight_per_serving_g: grams}) when not is_nil(grams),
    do: grams

  def raw_weight_per_serving(_recipe), do: nil

  def roles, do: @roles
end
