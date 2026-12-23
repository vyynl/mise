defmodule Mise.Recipes.RecipeRating do
  @moduledoc """
  A household member's half-star rating and optional comment for one recipe.

  Ratings are unique per `(recipe_id, user_id)`. `rating_date` records when the
  recipe was eaten; the context defaults it to today and rejects future dates.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @half_steps [0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0]

  schema "recipe_ratings" do
    field :rating, :decimal
    field :comment, :string
    field :rating_date, :date
    field :user_id, :integer

    belongs_to :recipe, Mise.Recipes.Recipe

    timestamps(type: :utc_datetime)
  end

  def changeset(rating, attrs) do
    rating
    |> cast(attrs, [:recipe_id, :user_id, :rating, :comment, :rating_date])
    |> normalize_comment()
    |> validate_required([:recipe_id, :user_id, :rating, :rating_date])
    |> validate_rating_date_not_future()
    |> validate_number(:rating,
      greater_than_or_equal_to: 0.5,
      less_than_or_equal_to: 5,
      message: "must be between 0.5 and 5 stars"
    )
    |> validate_half_step(:rating)
    |> validate_length(:comment, max: 2_000)
    |> unique_constraint([:recipe_id, :user_id])
  end

  @doc "The ten selectable half-star values."
  def half_steps, do: @half_steps

  defp normalize_comment(changeset) do
    update_change(changeset, :comment, fn
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end

      value ->
        value
    end)
  end

  defp validate_rating_date_not_future(changeset) do
    case get_field(changeset, :rating_date) do
      %Date{} = date ->
        if Date.compare(date, Date.utc_today()) == :gt do
          add_error(changeset, :rating_date, "cannot be in the future")
        else
          changeset
        end

      _other ->
        changeset
    end
  end

  defp validate_half_step(changeset, field) do
    case get_field(changeset, field) do
      %Decimal{} = value ->
        doubled = Decimal.mult(value, Decimal.new(2))

        if Decimal.equal?(doubled, Decimal.round(doubled, 0)) do
          changeset
        else
          add_error(changeset, field, "must be in half-star steps")
        end

      _other ->
        changeset
    end
  end
end
