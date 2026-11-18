defmodule Mise.Ingredients do
  @moduledoc """
  Ingredient catalog, generic seeding, and the barcode confirmation flow.

  This context is the only writer of `ingredients`. Recipes and the planner read
  through `Mise.Ingredients.InternalApi` or the public read functions here.

  ## Generic seeding

  Recipes can reference ingredients that nobody has scanned yet. Rather than
  blocking a plan, `find_or_create_stub/2` creates a record marked
  `:generic_pending_review` with an inferred category and (usually) no macros.
  The review UI promotes it to `:manual`. Until then the planner treats missing
  macros as unknown, not as zero.

  ## Spices

  Spices are real rows but contribute zero macros to planner math
  (`Ingredient.planner_macros/1`). That invariant lives on the schema so no
  caller can accidentally count them.
  """

  import Ecto.Query

  alias Mise.Ingredients.{Categories, Ingredient, PurchaseUnits}
  alias Mise.Repo

  # ---------------------------------------------------------------------------
  # Reads
  # ---------------------------------------------------------------------------

  def list_ingredients(opts \\ []) do
    Ingredient
    |> filter_category(opts[:category])
    |> search(opts[:query])
    |> order_by([i], asc: i.canonical_name)
    |> Repo.all()
  end

  def list_pending_review do
    Repo.all(
      from i in Ingredient,
        where: i.source == :generic_pending_review,
        order_by: [asc: i.canonical_name]
    )
  end

  def get_ingredient(id) when is_integer(id), do: Repo.get(Ingredient, id)
  def get_ingredient(_), do: nil

  def get_ingredient!(id), do: Repo.get!(Ingredient, id)

  def get_by_barcode(barcode) when is_binary(barcode) do
    Repo.get_by(Ingredient, barcode: barcode)
  end

  def get_by_barcode(_), do: nil

  @doc """
  Finds an ingredient by canonical name or alias (case-insensitive).
  """
  def get_by_name(name) when is_binary(name) do
    key = Ingredient.normalize_name(name)

    if key == "" do
      nil
    else
      Repo.one(
        from i in Ingredient,
          where:
            i.name_key == ^key or fragment("instr(lower(?), ?) > 0", i.aliases, ^quoted(key)),
          limit: 1
      )
    end
  end

  def get_by_name(_), do: nil

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  def create_ingredient(attrs) do
    %Ingredient{}
    |> Ingredient.changeset(prepare(attrs))
    |> Repo.insert()
  end

  def update_ingredient(%Ingredient{} = ingredient, attrs) do
    ingredient
    |> Ingredient.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Reviews a pending (or imported) ingredient and promotes it to a human-owned
  record. Edits to a barcode-sourced record keep the `:manual_over_off` audit
  marker; everything else becomes `:manual` unless an explicit source is given.
  """
  def confirm_ingredient(%Ingredient{} = ingredient, attrs \\ %{}) do
    source = Map.get(attrs, :source, default_confirmed_source(ingredient))
    update_ingredient(ingredient, Map.put(attrs, :source, source))
  end

  @doc """
  Saves the result of a barcode confirmation. An existing barcode updates its
  record; a new barcode creates one.
  """
  def save_scanned(barcode, attrs) do
    case get_by_barcode(barcode) do
      %Ingredient{} = existing ->
        update_ingredient(existing, Map.put(attrs, :barcode, barcode))

      nil ->
        create_ingredient(Map.put(attrs, :barcode, barcode))
    end
  end

  def delete_ingredient(%Ingredient{} = ingredient) do
    Repo.delete(ingredient)
  end

  @doc """
  Generic seed used by the recipe importer.

  Idempotent: returns the existing record when the name (or an alias) is known.
  Pass `:category`, `:aliases` and macro fields to enrich the stub.
  """
  def find_or_create_stub(name, opts \\ []) when is_binary(name) do
    case Ingredient.normalize_name(name) do
      "" -> {:error, :invalid_name}
      _key -> do_find_or_create_stub(name, opts)
    end
  end

  defp do_find_or_create_stub(name, opts) do
    case get_by_name(name) do
      %Ingredient{} = existing -> {:ok, existing}
      nil -> insert_stub(name, opts)
    end
  end

  defp insert_stub(name, opts) do
    attrs =
      %{
        canonical_name: String.trim(name),
        aliases: Keyword.get(opts, :aliases, []),
        category: Keyword.get(opts, :category) || Categories.infer(name),
        source: :generic_pending_review
      }
      |> put_macros(opts)

    case create_ingredient(attrs) do
      {:ok, ingredient} -> {:ok, ingredient}
      {:error, %Ecto.Changeset{} = changeset} -> recover_stub_race(name, changeset)
    end
  end

  # Lost a race with another importer: return the winner.
  defp recover_stub_race(name, %Ecto.Changeset{errors: errors} = changeset) do
    if Keyword.has_key?(errors, :name_key) do
      case get_by_name(name) do
        %Ingredient{} = existing -> {:ok, existing}
        _ -> {:error, changeset}
      end
    else
      {:error, changeset}
    end
  end

  @doc """
  Seeds purchase-unit defaults (onion → each, cabbage → head, herbs → bunch…).
  Returns the number of ingredients created or enriched.
  """
  def seed_defaults do
    Enum.reduce(PurchaseUnits.defaults(), 0, fn default, count ->
      count + seed_default(default)
    end)
  end

  defp seed_default(default) do
    case get_by_name(default.name) do
      nil -> insert_default(default)
      %Ingredient{} = existing -> enrich_default(existing, default)
    end
  end

  defp insert_default(default) do
    case create_ingredient(default_attrs(default)) do
      {:ok, _ingredient} -> 1
      {:error, _changeset} -> 0
    end
  end

  defp enrich_default(existing, default) do
    if is_nil(existing.default_unit) or is_nil(existing.default_grams_per_unit) do
      update_default(existing, default)
    else
      0
    end
  end

  defp update_default(existing, default) do
    case update_ingredient(existing, %{
           default_unit: default.unit,
           default_grams_per_unit: Decimal.new(default.grams)
         }) do
      {:ok, _ingredient} -> 1
      {:error, _changeset} -> 0
    end
  end

  defp default_attrs(default) do
    %{
      canonical_name: default.name,
      aliases: default.aliases,
      category: default.category,
      is_perishable: Categories.perishable?(default.category),
      source: :manual,
      default_unit: default.unit,
      default_grams_per_unit: Decimal.new(default.grams)
    }
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp prepare(attrs) do
    attrs
    |> Map.put_new(:source, :manual)
    |> derive_perishable()
  end

  defp derive_perishable(attrs) do
    if Map.has_key?(attrs, :is_perishable) do
      attrs
    else
      Map.put(attrs, :is_perishable, Categories.perishable?(Map.get(attrs, :category)))
    end
  end

  defp put_macros(attrs, opts) do
    Enum.reduce([:kcal, :protein_g, :carbs_g, :fat_g, :density_g_per_ml], attrs, fn key, acc ->
      case Keyword.get(opts, key) do
        nil -> acc
        value -> Map.put(acc, key, value)
      end
    end)
  end

  defp default_confirmed_source(%Ingredient{source: source})
       when source in [:off, :manual_over_off],
       do: :manual_over_off

  defp default_confirmed_source(_ingredient), do: :manual

  defp filter_category(query, nil), do: query

  defp filter_category(query, category) do
    case category_atom(category) do
      nil -> query
      atom -> where(query, [i], i.category == ^atom)
    end
  end

  defp search(query, nil), do: query

  defp search(query, ""), do: query

  defp search(query, term) when is_binary(term) do
    key = Ingredient.normalize_name(term)

    where(
      query,
      [i],
      fragment("instr(?, ?) > 0", i.name_key, ^key) or
        fragment("instr(lower(?), ?) > 0", i.aliases, ^key)
    )
  end

  defp category_atom(category) when is_atom(category) do
    if category in Ingredient.categories(), do: category
  end

  defp category_atom(category) when is_binary(category) do
    Enum.find(Ingredient.categories(), &(Atom.to_string(&1) == category))
  end

  defp category_atom(_), do: nil

  defp quoted(key), do: Jason.encode!(key)
end
