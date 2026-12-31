defmodule Mise.Freezer.Batch do
  @moduledoc "One cooked batch stored in the freezer, with portions remaining."

  use Ecto.Schema
  import Ecto.Changeset

  schema "freezer_batches" do
    field :name, :string
    field :cooked_on, :date
    field :portions_initial, :integer
    field :portions_remaining, :integer
    field :notes, :string

    belongs_to :recipe, Mise.Recipes.Recipe
    field :created_by_id, :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(batch, attrs) do
    batch
    |> cast(attrs, [
      :recipe_id,
      :name,
      :cooked_on,
      :portions_initial,
      :portions_remaining,
      :notes,
      :created_by_id
    ])
    |> validate_required([:cooked_on, :portions_initial, :portions_remaining])
    |> validate_number(:portions_initial, greater_than: 0)
    |> validate_number(:portions_remaining, greater_than_or_equal_to: 0)
    |> validate_length(:name, max: 200)
    |> validate_length(:notes, max: 1_000)
    |> validate_name_or_recipe()
  end

  defp validate_name_or_recipe(changeset) do
    if is_nil(get_field(changeset, :recipe_id)) and
         blank?(get_field(changeset, :name)) do
      add_error(changeset, :name, "is required when no recipe is linked")
    else
      changeset
    end
  end

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false
end
