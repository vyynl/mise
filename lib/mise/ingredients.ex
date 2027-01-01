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

  alias Mise.{Categories, Measurement, Text}

  alias Mise.Ingredients.{
    Ingredient,
    IngredientUnitConversion,
    Matcher,
    Merge,
    PurchaseUnits,
    Usda,
    UsdaPrefillWorker
  }

  alias Mise.Repo

  @prefill_fields [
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
    :added_sugars_g
  ]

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

  @doc "Catalog ingredients by id as a `%{id => ingredient}` map (empty for no ids)."
  def get_ingredients(ids) when is_list(ids) do
    ids =
      ids
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()

    case ids do
      [] ->
        %{}

      ids ->
        Ingredient
        |> where([i], i.id in ^ids)
        |> Repo.all()
        |> Map.new(&{&1.id, &1})
    end
  end

  def get_ingredients(_ids), do: %{}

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

  @doc """
  Ranked import candidates for a cleaned ingredient name (best first, max 3).

  Options: `:ingredients` to reuse one preloaded catalog for a batch import.
  """
  def match_candidates(name, opts \\ []), do: Matcher.candidates(name, opts)

  @doc "Best ranked match, or nil."
  def match_ingredient(name, opts \\ []), do: Matcher.best(name, opts)

  @doc "Best match above the auto-link threshold, or nil."
  def auto_match(name, opts \\ []), do: Matcher.auto(name, opts)

  @doc """
  Adds a cleaned import name as an alias. Idempotent; ignores the canonical
  name and aliases that already exist. Returns `{:ok, ingredient}`.
  """
  def learn_alias(%Ingredient{} = ingredient, name) do
    alias_name = String.trim(to_string(name))
    key = Ingredient.normalize_name(alias_name)

    cond do
      key == "" ->
        {:ok, ingredient}

      key == ingredient.name_key ->
        {:ok, ingredient}

      Enum.any?(ingredient.aliases, &(Ingredient.normalize_name(&1) == key)) ->
        {:ok, ingredient}

      true ->
        update_ingredient(ingredient, %{aliases: ingredient.aliases ++ [alias_name]})
    end
  end

  @doc "Per-ingredient grams-per-unit rows. Pass `:conversions` to reuse a batch."
  def unit_conversions(%Ingredient{id: id}, opts \\ []) do
    case Keyword.get(opts, :conversions) do
      nil ->
        Repo.all(
          from c in IngredientUnitConversion,
            where: c.ingredient_id == ^id,
            order_by: [asc: c.unit]
        )

      map when is_map(map) ->
        Map.get(map, id, [])

      list when is_list(list) ->
        Enum.filter(list, &(&1.ingredient_id == id))
    end
  end

  @doc """
  Converts an entered amount to grams through explicit mass units, a density, a
  per-ingredient conversion row, or a count conversion. Returns
  `{grams | nil, source}`; it never guesses.
  """
  def grams_for(%Ingredient{} = ingredient, quantity, unit, dimension, opts \\ []) do
    cond do
      is_nil(quantity) ->
        {nil, :none}

      Measurement.dimension(unit) == :mass ->
        {Measurement.mass_in_grams(quantity, unit), :unit_table}

      dimension == :volume or Measurement.dimension(unit) == :volume ->
        volume_grams(ingredient, quantity, unit, opts)

      dimension == :count ->
        count_grams(ingredient, quantity, unit, opts)

      true ->
        {nil, :none}
    end
  end

  defp volume_grams(ingredient, quantity, unit, opts) do
    conversion = find_conversion(ingredient, unit, opts)

    cond do
      conversion ->
        {Decimal.mult(quantity, conversion.grams_per_unit), :unit_table}

      ingredient.density_g_per_ml && Measurement.volume_in_ml(quantity, unit) ->
        {Decimal.mult(Measurement.volume_in_ml(quantity, unit), ingredient.density_g_per_ml),
         :density}

      unit == ingredient.default_unit && ingredient.default_grams_per_unit ->
        {Decimal.mult(quantity, ingredient.default_grams_per_unit), :unit_table}

      true ->
        {nil, :none}
    end
  end

  defp count_grams(ingredient, quantity, unit, opts) do
    conversion = find_conversion(ingredient, unit, opts)

    cond do
      ingredient.grams_per_count_unit ->
        {Decimal.mult(quantity, ingredient.grams_per_count_unit), :unit_table}

      conversion ->
        {Decimal.mult(quantity, conversion.grams_per_unit), :unit_table}

      unit == ingredient.default_unit && ingredient.default_grams_per_unit ->
        {Decimal.mult(quantity, ingredient.default_grams_per_unit), :unit_table}

      true ->
        {nil, :none}
    end
  end

  defp find_conversion(ingredient, unit, opts) do
    ingredient
    |> unit_conversions(opts)
    |> Enum.find(&(&1.unit == unit))
  end

  @doc "Batch-loads conversion rows as `%{ingredient_id => [conversion]}`."
  def conversions_for(ingredient_ids) when is_list(ingredient_ids) do
    ids = Enum.filter(ingredient_ids, &is_integer/1)

    if ids == [] do
      %{}
    else
      Repo.all(
        from c in IngredientUnitConversion,
          where: c.ingredient_id in ^ids,
          order_by: [asc: c.ingredient_id, asc: c.unit]
      )
      |> Enum.group_by(& &1.ingredient_id)
    end
  end

  @doc "Creates or updates a per-ingredient grams-per-unit row."
  def put_unit_conversion(%Ingredient{} = ingredient, unit, grams, source \\ :manual) do
    attrs = %{ingredient_id: ingredient.id, unit: unit, grams_per_unit: grams, source: source}

    case Repo.get_by(IngredientUnitConversion, ingredient_id: ingredient.id, unit: unit) do
      nil ->
        %IngredientUnitConversion{}
        |> IngredientUnitConversion.changeset(attrs)
        |> Repo.insert()

      conversion ->
        conversion |> IngredientUnitConversion.changeset(attrs) |> Repo.update()
    end
  end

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
    |> Ingredient.changeset(sync_waste_tracking(attrs))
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

  @doc """
  Merges `source` into `target`.

  Recipe lines, shopping rows, recommendation links, aliases and unit
  conversions move to the target; the source row is then deleted. Returns
  `{:ok, target}` or `{:error, reason}`.
  """
  def merge_ingredients(%Ingredient{} = source, %Ingredient{} = target),
    do: Merge.merge(source, target)

  def merge_ingredients(_source, _target), do: {:error, :not_found}

  @doc """
  Deletes an ingredient. Recipe lines and shopping rows keep their text through
  the foreign keys; recommendation links to the ingredient are removed.
  """
  def delete_ingredient(%Ingredient{} = ingredient), do: Merge.delete(ingredient)
  def delete_ingredient(_ingredient), do: {:error, :not_found}

  @doc """
  Deletes several ingredients by id through the same per-row delete action.
  Returns `{deleted_ingredients, failed_ids}`; a missing or failing row does
  not stop the rest of the selection.
  """
  def delete_ingredients(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.reduce({[], []}, &delete_one_ingredient/2)
    |> then(fn {deleted, failed} -> {Enum.reverse(deleted), Enum.reverse(failed)} end)
  end

  def delete_ingredients(_ids), do: {[], []}

  defp delete_one_ingredient(id, {deleted, failed}) do
    case get_ingredient(id) do
      nil ->
        {deleted, [id | failed]}

      %Ingredient{} = ingredient ->
        collect_deleted(delete_ingredient(ingredient), id, deleted, failed)
    end
  end

  defp collect_deleted({:ok, deleted_ingredient}, _id, deleted, failed) do
    {[deleted_ingredient | deleted], failed}
  end

  defp collect_deleted({:error, _reason}, id, deleted, failed) do
    {deleted, [id | failed]}
  end

  @doc """
  Prefills a pending imported ingredient's macros from USDA FoodData Central by
  name. Keeps `source: :generic_pending_review` so a human still reviews it;
  never overwrites existing macro values or confirmed ingredients.
  """
  def prefill_from_usda(ingredient, opts \\ [])

  def prefill_from_usda(%Ingredient{} = ingredient, opts) do
    if prefillable?(ingredient) do
      with {:ok, %{per_100g: per_100g}} <- Usda.lookup_name(ingredient.canonical_name, opts) do
        update_ingredient(ingredient, prefill_attrs(per_100g))
      end
    else
      {:ok, ingredient}
    end
  end

  def prefill_from_usda(_ingredient, _opts), do: {:error, :not_found}

  @doc "Enqueues idempotent USDA name-prefill jobs for pending ingredient ids."
  def enqueue_usda_prefill(ingredient_ids) when is_list(ingredient_ids) do
    jobs =
      ingredient_ids
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Enum.map(fn id ->
        UsdaPrefillWorker.new(%{"ingredient_id" => id})
      end)

    case jobs do
      [] ->
        :ok

      jobs ->
        case Oban.insert_all(jobs) do
          {:error, _reason} -> :error
          _inserted -> :ok
        end
    end
  end

  def enqueue_usda_prefill(_ids), do: :ok

  defp prefill_attrs(per_100g) do
    %{source: :generic_pending_review, prefill_source: "usda"}
    |> Map.merge(Map.take(per_100g, @prefill_fields))
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp prefillable?(%Ingredient{source: :generic_pending_review} = ingredient) do
    Enum.all?(
      [ingredient.kcal, ingredient.protein_g, ingredient.carbs_g, ingredient.fat_g],
      &is_nil/1
    )
  end

  defp prefillable?(_ingredient), do: false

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
      %Ingredient{} = existing -> enrich_stub_defaults(existing, opts)
      nil -> insert_stub(name, opts)
    end
  end

  @doc """
  Fills missing purchase-unit defaults on a generic pending stub from an import
  line: count units first, volume for spices, grams otherwise. Confirmed/manual
  ingredients are never touched.
  """
  def enrich_stub_defaults(%Ingredient{} = ingredient, opts) when is_list(opts) do
    if ingredient.source == :generic_pending_review do
      updates = stub_default_updates(ingredient, opts)
      if map_size(updates) == 0, do: {:ok, ingredient}, else: update_or_keep(ingredient, updates)
    else
      {:ok, ingredient}
    end
  end

  def enrich_stub_defaults(%Ingredient{} = ingredient, _opts), do: {:ok, ingredient}

  defp update_or_keep(ingredient, updates) do
    case update_ingredient(ingredient, updates) do
      {:ok, updated} -> {:ok, updated}
      {:error, _changeset} -> {:ok, ingredient}
    end
  end

  defp stub_default_updates(ingredient, opts) do
    %{}
    |> maybe_put_missing(:default_unit, ingredient.default_unit, Keyword.get(opts, :default_unit))
    |> maybe_put_missing(
      :default_grams_per_unit,
      ingredient.default_grams_per_unit,
      Keyword.get(opts, :default_grams_per_unit)
    )
  end

  defp maybe_put_missing(acc, _key, existing, _value) when not is_nil(existing), do: acc
  defp maybe_put_missing(acc, _key, _existing, nil), do: acc
  defp maybe_put_missing(acc, key, _existing, value), do: Map.put(acc, key, value)

  @doc """
  Derives import purchase defaults for a parsed ingredient line.

  Returns keyword options for `find_or_create_stub/2`: category, default_unit
  and default_grams_per_unit. Count wins over a parenthetical mass equivalent,
  spices default to a volume unit, everything else defaults to grams.
  """
  def import_defaults(name, parsed) when is_binary(name) and is_map(parsed) do
    category = Categories.infer(name)
    components = List.wrap(Map.get(parsed, :measurement_components) || [])
    {unit, quantity} = import_unit(name, category, parsed, components)
    grams = import_grams(unit, quantity, parsed, components)

    [category: category, default_unit: unit] ++
      if(grams, do: [default_grams_per_unit: grams], else: [])
  end

  def import_defaults(_name, _parsed), do: []

  defp import_unit(name, category, parsed, components) do
    primary = List.first(components)

    count_component =
      Enum.find(components, fn component ->
        component_unit(component) |> count_unit_dimension?()
      end)

    cond do
      count_component != nil ->
        {component_unit(count_component), component_quantity(count_component)}

      parsed_amount_dimension(parsed) == :count ->
        {clean_unit(Map.get(parsed, :unit)) || "each",
         component_quantity(primary) || Map.get(parsed, :quantity)}

      category == :spices or Categories.spice?(name) ->
        import_spice_unit(parsed, primary)

      true ->
        {"g", component_quantity(primary) || Map.get(parsed, :quantity)}
    end
  end

  defp import_spice_unit(parsed, primary) do
    quantity = component_quantity(primary) || Map.get(parsed, :quantity)
    volume = Map.get(parsed, :unit)

    if parsed_amount_dimension(parsed) == :volume and volume in ~w(ml l cup tbsp tsp) do
      {volume, quantity}
    else
      {"tsp", quantity}
    end
  end

  defp import_grams(unit, quantity, parsed, components) do
    cond do
      is_nil(quantity) or not match?(%Decimal{}, quantity) ->
        nil

      Decimal.compare(quantity, Decimal.new(0)) != :gt ->
        nil

      mass = Map.get(parsed, :grams) || mass_from_components(components) ->
        Decimal.div(mass, quantity)

      unit == "g" ->
        Decimal.new(1)

      true ->
        nil
    end
  end

  defp parsed_amount_dimension(parsed) do
    case Map.get(parsed, :amount_dimension) do
      nil ->
        case Map.get(parsed, :dimension) do
          :count -> :count
          :volume -> :volume
          :mass -> :mass
          _ -> nil
        end

      dimension ->
        dimension
    end
  end

  defp component_unit(%{} = component),
    do: Map.get(component, "unit") || Map.get(component, :unit)

  defp component_unit(_), do: nil

  defp component_quantity(%{} = component) do
    value = Map.get(component, "value") || Map.get(component, :value)
    if is_binary(value), do: decimal_or_nil(value), else: value
  end

  defp component_quantity(_), do: nil

  defp count_unit_dimension?(unit) when is_binary(unit) do
    case Measurement.unit(unit) do
      {:ok, _unit, :count} -> true
      _ -> false
    end
  end

  defp count_unit_dimension?(_), do: false

  defp clean_unit(unit) when unit in [nil, "", "each"], do: nil
  defp clean_unit(unit) when is_binary(unit), do: unit
  defp clean_unit(_), do: nil

  defp mass_from_components(components) do
    components
    |> Enum.reverse()
    |> Enum.find_value(fn component ->
      unit = component_unit(component)

      case Measurement.mass_in_grams(component_quantity(component), unit) do
        %Decimal{} = grams -> grams
        _ -> nil
      end
    end)
  end

  defp decimal_or_nil(value) do
    case Decimal.parse(value) do
      {decimal, _} -> decimal
      :error -> nil
    end
  end

  defp insert_stub(name, opts) do
    attrs =
      %{
        canonical_name: name |> Text.decode_entities() |> String.trim(),
        aliases: Keyword.get(opts, :aliases, []) |> Enum.map(&Text.decode_entities/1),
        category: Keyword.get(opts, :category) || Categories.infer(name),
        source: :generic_pending_review
      }
      |> put_import_defaults(opts)
      |> put_macros(opts)

    case create_ingredient(attrs) do
      {:ok, ingredient} -> {:ok, ingredient}
      {:error, %Ecto.Changeset{} = changeset} -> recover_stub_race(name, changeset)
    end
  end

  defp put_import_defaults(attrs, opts) do
    Map.merge(attrs, Map.new(Keyword.take(opts, [:default_unit, :default_grams_per_unit])))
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
    |> derive_waste_tracked()
  end

  defp derive_perishable(attrs) do
    if Map.has_key?(attrs, :is_perishable) do
      attrs
    else
      Map.put(attrs, :is_perishable, Categories.perishable?(Map.get(attrs, :category)))
    end
  end

  # Waste is perishability policy: perishables count, shelf-stable items do not.
  # An explicit waste_tracked wins so callers can still override it.
  defp derive_waste_tracked(attrs) do
    if Map.has_key?(attrs, :waste_tracked) do
      attrs
    else
      Map.put(attrs, :waste_tracked, Map.get(attrs, :is_perishable, false))
    end
  end

  defp sync_waste_tracking(attrs) do
    if Map.has_key?(attrs, :waste_tracked) or not Map.has_key?(attrs, :is_perishable) do
      attrs
    else
      Map.put(attrs, :waste_tracked, Map.get(attrs, :is_perishable))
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
