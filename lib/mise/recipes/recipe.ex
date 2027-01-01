defmodule Mise.Recipes.Recipe do
  @moduledoc """
  A recipe, its structured ingredient lines, and the composition graph.

  `raw_ingredients` preserves the imported text verbatim; `recipe_ingredients`
  is the structured projection the planner and shopping list use. Every recipe
  has a public URL at `/r/:slug`; `public` only controls whether it appears in
  the unauthenticated `/browse` catalog.

  ## Time model

  `prep_minutes` and `cook_minutes` are elapsed time: `elapsed_minutes/1` is
  their sum for scheduling and display. `active_minutes` is the hands-on time a
  cook is actually at the stove. When it is absent, the deterministic fallback
  is `prep_minutes` (hands-on prep), then total elapsed time. Old rows and
  imports therefore keep a conservative estimate until someone corrects it.

  ## Weight model

  `cooked_weight_per_serving_g` is a manual override. Otherwise a cooked weight
  is derived from `raw_weight_per_serving_g * yield_multiplier_cooked`. When
  neither is available the weight is `:unknown`, never guessed.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Recipes.{Instructions, StringList}
  alias Mise.Text

  @roles [:entree, :side, :snack, :breakfast, :dessert, :sauce, :bread, :drink, :component]
  @meal_tags [:breakfast, :lunch, :dinner, :snacks]

  schema "recipes" do
    field :slug, :string
    field :title, :string
    field :role, Ecto.Enum, values: @roles, default: :entree
    field :meal_breakfast, :boolean, default: false
    field :meal_lunch, :boolean, default: false
    field :meal_dinner, :boolean, default: false
    field :meal_snacks, :boolean, default: false
    field :source_url, :string
    field :cuisine, :string
    field :main_protein, :string
    field :skill_level, :integer
    field :chef_or_origin, :string
    field :manual_tags, StringList, default: []
    field :meal_tag_default_version, :integer, default: 1
    field :servings, :integer, default: 2
    field :prep_minutes, :integer
    field :cook_minutes, :integer
    field :active_minutes, :integer
    field :passive_minutes, :integer
    field :passive_note, :string
    field :instructions, :string
    field :image_url, :string
    field :notes, :string
    field :raw_ingredients, StringList, default: []
    field :yield_multiplier_cooked, :decimal
    field :cooked_weight_per_serving_g, :decimal
    field :raw_weight_per_serving_g, :decimal
    field :public, :boolean, default: false
    field :last_cooked_on, :date
    field :created_by, :integer

    belongs_to :creator, Mise.Accounts.User, foreign_key: :created_by, define_field: false
    belongs_to :parent_recipe, __MODULE__

    has_many :recipe_ingredients, Mise.Recipes.RecipeIngredient,
      foreign_key: :recipe_id,
      preload_order: [asc: :display_order]

    timestamps(type: :utc_datetime)
  end

  def changeset(recipe, attrs) do
    attrs = normalize_text_fields(attrs)
    attrs = default_meal_tags_on_insert(recipe, attrs)
    attrs = default_meal_tag_version_on_insert(recipe, attrs)

    recipe
    |> cast(attrs, [
      :slug,
      :title,
      :role,
      :meal_breakfast,
      :meal_lunch,
      :meal_dinner,
      :meal_snacks,
      :source_url,
      :cuisine,
      :main_protein,
      :skill_level,
      :manual_tags,
      :meal_tag_default_version,
      :chef_or_origin,
      :servings,
      :prep_minutes,
      :cook_minutes,
      :active_minutes,
      :passive_minutes,
      :passive_note,
      :instructions,
      :image_url,
      :notes,
      :parent_recipe_id,
      :raw_ingredients,
      :yield_multiplier_cooked,
      :cooked_weight_per_serving_g,
      :raw_weight_per_serving_g,
      :public,
      :last_cooked_on,
      :created_by
    ])
    |> validate_required([:title, :role, :servings])
    |> validate_length(:title, min: 1, max: 200)
    |> validate_length(:slug, max: 100)
    |> validate_number(:servings, greater_than: 0)
    |> validate_number(:prep_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:cook_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:active_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:passive_minutes, greater_than_or_equal_to: 0)
    |> validate_number(:skill_level, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> validate_length(:passive_note, max: 200)
    |> validate_number(:yield_multiplier_cooked, greater_than: 0)
    |> validate_number(:cooked_weight_per_serving_g, greater_than: 0)
    |> validate_number(:raw_weight_per_serving_g, greater_than: 0)
    |> unique_constraint(:slug)
  end

  defp normalize_text_fields(attrs) do
    attrs
    |> decode_text_field(:title)
    |> decode_text_field(:cuisine)
    |> decode_text_field(:chef_or_origin)
    |> normalize_text_field(:instructions)
    |> normalize_text_field(:notes)
  end

  defp normalize_text_field(attrs, key) do
    case Map.get(attrs, key) do
      value when is_binary(value) -> Map.put(attrs, key, Instructions.normalize_text(value))
      _other -> attrs
    end
  end

  defp decode_text_field(attrs, key) do
    attrs_atom = Map.put(attrs, key, Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key)))
    value = Map.get(attrs_atom, key)

    if is_binary(value) do
      Map.put(attrs_atom, key, Text.decode_entities(value))
    else
      attrs
    end
  end

  @doc """
  The meal tags a new recipe starts with, derived from its culinary role.

  Tags are the planner's eligibility vocabulary; `role` still describes the
  dish. A user can override or clear every tag in the form, so this is only a
  starting point.
  """
  def default_meal_tags(:breakfast), do: %{meal_breakfast: true}
  def default_meal_tags(:snack), do: %{meal_lunch: true, meal_snacks: true}

  def default_meal_tags(role) when role in [:entree, :side, :sauce], do: %{meal_dinner: true}

  def default_meal_tags(role) when role in [:bread, :drink],
    do: %{meal_breakfast: true, meal_lunch: true, meal_dinner: true}

  def default_meal_tags(:dessert), do: %{meal_snacks: true}
  def default_meal_tags(_role), do: %{}

  @doc "The meal tags set on a recipe, in canonical order."
  def meal_tags(%__MODULE__{} = recipe) do
    Enum.filter(@meal_tags, &meal_tag_set?(recipe, &1))
  end

  @doc "True when the recipe is eligible for the given slot type."
  def slot_compatible?(%__MODULE__{} = recipe, slot_type) do
    case slot_type do
      :breakfast -> recipe.meal_breakfast == true
      :lunch -> recipe.meal_lunch == true
      :dinner -> recipe.meal_dinner == true
      :snack -> recipe.meal_snacks == true
      _other -> false
    end
  end

  def slot_compatible?(role, slot_type) when is_atom(role) do
    default_meal_tags(role)
    |> Map.get(tag_field(slot_type), false)
  end

  def slot_compatible?(_recipe, _slot_type), do: false

  defp meal_tag_set?(recipe, :breakfast), do: recipe.meal_breakfast == true
  defp meal_tag_set?(recipe, :lunch), do: recipe.meal_lunch == true
  defp meal_tag_set?(recipe, :dinner), do: recipe.meal_dinner == true
  defp meal_tag_set?(recipe, :snacks), do: recipe.meal_snacks == true

  defp tag_field(:breakfast), do: :meal_breakfast
  defp tag_field(:lunch), do: :meal_lunch
  defp tag_field(:dinner), do: :meal_dinner
  defp tag_field(:snack), do: :meal_snacks
  defp tag_field(_slot_type), do: :meal_unknown

  @doc """
  Roles a slot may accept, kept for presentation only.

  Planning eligibility is decided by meal tags (`slot_compatible?/2`).
  `component` and `sauce` never fill a slot alone.
  """
  def slot_roles(:breakfast), do: [:breakfast, :bread, :drink, :side]
  def slot_roles(:lunch), do: [:entree, :side, :sauce, :snack]
  def slot_roles(:dinner), do: [:entree, :side, :sauce]
  def slot_roles(:snack), do: [:snack, :dessert, :side]
  def slot_roles(_), do: [:entree]

  # A brand-new recipe starts from its role's tags unless the caller supplied
  # tag fields explicitly (the form always does, so clearing every box sticks).
  defp default_meal_tags_on_insert(recipe, attrs) do
    if is_nil(recipe.id) and not meal_tag_attrs?(attrs) do
      role = attrs_role(attrs)
      Map.merge(default_meal_tags(role), Map.new(attrs))
    else
      attrs
    end
  end

  defp default_meal_tag_version_on_insert(recipe, attrs) do
    if is_nil(recipe.id) and
         not (Map.has_key?(attrs, :meal_tag_default_version) or
                Map.has_key?(attrs, "meal_tag_default_version")) do
      Map.put(attrs, :meal_tag_default_version, 2)
    else
      attrs
    end
  end

  defp meal_tag_attrs?(attrs) do
    Enum.any?(Map.keys(Map.new(attrs)), &(tag_field_for_key(&1) != nil))
  end

  defp tag_field_for_key(key)
       when key in [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks],
       do: key

  defp tag_field_for_key(key) when is_binary(key) do
    Enum.find([:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks], fn field ->
      Atom.to_string(field) == key
    end)
  end

  defp tag_field_for_key(_key), do: nil

  defp attrs_role(attrs) do
    case Map.get(Map.new(attrs), :role) || Map.get(Map.new(attrs), "role") do
      nil -> :entree
      role when is_atom(role) -> role
      role when is_binary(role) -> Enum.find(@roles, :entree, &(Atom.to_string(&1) == role))
      _other -> :entree
    end
  end

  @tag_fields [
    :cuisine,
    :main_protein,
    :skill_level,
    :role,
    :meal_breakfast,
    :meal_lunch,
    :meal_dinner,
    :meal_snacks,
    :prep_minutes,
    :cook_minutes,
    :active_minutes
  ]
  def tag_fields, do: @tag_fields

  @doc "Tag fields locked by an explicit human edit."
  def manual_tag?(%__MODULE__{manual_tags: tags}, field) do
    to_string(field) in (tags || [])
  end

  def manual_tag?(_recipe, _field), do: false

  @doc "Meal tags that still carry the old role-default version and need review."
  def meal_tags_need_review?(%__MODULE__{} = recipe) do
    (recipe.meal_tag_default_version || 1) < 2 and recipe.meal_lunch == true and
      recipe.role in [:entree, :side, :sauce]
  end

  @doc """
  Hands-on minutes for one batch of this recipe.

  Explicit `active_minutes` wins. A legacy row falls back to `prep_minutes`,
  which is the hands-on phase of an import, and finally to elapsed time so a
  cook with only `cookTime` is never treated as free.
  """
  def active_minutes(%__MODULE__{active_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def active_minutes(%__MODULE__{prep_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def active_minutes(%__MODULE__{cook_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def active_minutes(_recipe), do: 0

  @doc "Elapsed minutes for one batch: prep plus cook, for scheduling and display."
  def elapsed_minutes(%__MODULE__{prep_minutes: prep, cook_minutes: cook}) do
    [prep, cook]
    |> Enum.filter(&is_integer/1)
    |> Enum.sum()
  end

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
