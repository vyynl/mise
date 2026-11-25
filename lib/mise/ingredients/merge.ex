defmodule Mise.Ingredients.Merge do
  @moduledoc """
  Catalog curation: merge one ingredient into another, or delete an ingredient
  without leaving dangling references.

  A merge moves recipe lines, shopping rows, recommendation links, aliases and
  unit conversions to the target, then deletes the source. It runs in one
  transaction and calls the owning contexts' typed `InternalApi` functions
  instead of writing their tables here.

  A delete removes recommendation links explicitly; recipe lines and shopping
  rows keep their names and raw text through the database's `nilify_all`
  foreign keys.
  """

  import Ecto.Query

  alias Mise.Ingredients.{Ingredient, IngredientUnitConversion}
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo
  alias Mise.ShoppingList.InternalApi, as: ShoppingListApi

  @copy_fields [
    :kcal,
    :protein_g,
    :carbs_g,
    :fat_g,
    :saturated_fat_g,
    :trans_fat_g,
    :cholesterol_mg,
    :sodium_mg,
    :fiber_g,
    :sugars_g,
    :added_sugars_g,
    :serving_size_g,
    :serving_units,
    :servings_per_container,
    :density_g_per_ml,
    :default_unit,
    :default_grams_per_unit,
    :display_unit,
    :grams_per_count_unit,
    :count_per_purchase_unit
  ]

  @doc "Merges `source` into `target` and returns the updated target."
  def merge(%Ingredient{id: id}, %Ingredient{id: id}), do: {:error, :same_ingredient}

  def merge(%Ingredient{} = source, %Ingredient{} = target) do
    Repo.transaction(fn -> do_merge(source, target) end)
  end

  def merge(_source, _target), do: {:error, :not_found}

  defp do_merge(source, target) do
    with :ok <- RecipesApi.reassign_ingredient(source.id, target.id),
         :ok <- ShoppingListApi.reassign_ingredient(source.id, target.id) do
      transfer_conversions(source, target)
      merge_and_delete(source, target)
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp merge_and_delete(source, target) do
    with {:ok, merged} <- merge_target(source, target),
         {:ok, _deleted} <- Repo.delete(source) do
      merged
    else
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc "Deletes an ingredient and its ingredient-targeted recommendation links."
  def delete(%Ingredient{} = ingredient) do
    Repo.transaction(fn ->
      :ok = RecipesApi.forget_ingredient(ingredient.id)

      case Repo.delete(ingredient) do
        {:ok, deleted} -> deleted
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  def delete(_ingredient), do: {:error, :not_found}

  defp merge_target(source, target) do
    attrs =
      source
      |> copy_missing(target)
      |> Map.put(:aliases, merged_aliases(source, target))

    target
    |> Ingredient.changeset(attrs)
    |> Repo.update()
  end

  defp copy_missing(source, target) do
    Enum.reduce(@copy_fields, %{}, fn field, attrs ->
      if is_nil(Map.get(target, field)) and not is_nil(Map.get(source, field)) do
        Map.put(attrs, field, Map.get(source, field))
      else
        attrs
      end
    end)
  end

  defp merged_aliases(source, target) do
    (target.aliases ++ [source.canonical_name | source.aliases])
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq_by(&Ingredient.normalize_name/1)
    |> Enum.reject(&(Ingredient.normalize_name(&1) == target.name_key))
  end

  defp transfer_conversions(source, target) do
    target_units =
      target.id
      |> conversions()
      |> Enum.map(& &1.unit)
      |> MapSet.new()

    source
    |> Map.fetch!(:id)
    |> conversions()
    |> Enum.each(fn conversion ->
      if MapSet.member?(target_units, conversion.unit) do
        Repo.delete!(conversion)
      else
        conversion
        |> Ecto.Changeset.change(ingredient_id: target.id)
        |> Repo.update!()
      end
    end)
  end

  defp conversions(ingredient_id) do
    Repo.all(
      from c in IngredientUnitConversion,
        where: c.ingredient_id == ^ingredient_id
    )
  end
end
