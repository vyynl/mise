defmodule Mise.Router.Validator do
  @moduledoc """
  Typed action validation with `Ecto.Changeset`.

  Each intent has a type map and required fields. Casting normalizes strings to
  ids, dates and decimals; validators enforce business shape (positive
  quantities, an http(s) URL, a Sunday week start, known weekdays and meal types, a
  non-empty resolution list). Validators do **no** database reads and no writes:
  commit handlers re-check existence and authorization at handling time.

  The payload is a proposal, not a commit. A validator success means "this could
  be executed", not "this is allowed for this user".
  """

  alias Mise.Router.Taxonomy
  alias Mise.Week

  @max_id 9_223_372_036_854_775_807

  @recipe_change_keys ~w(
    title role cuisine source_url chef_or_origin servings prep_minutes
    cook_minutes instructions image_url notes public raw_ingredients
    yield_multiplier_cooked cooked_weight_per_serving_g raw_weight_per_serving_g
  )
  @slot_change_keys ~w(
    cook_user_id source recipe_id leftover_of_slot_id batch_size override_notes
  )
  @component_keys ~w(title role instructions raw_ingredients servings)
  @slot_override_keys ~w(
    date slot_type user_id cook_user_id source recipe_id leftover_of_slot_id
    batch_size override_notes
  )
  @resolution_keys ~w(action reason slot_id ingredient_id recipe_id)
  @resolution_actions ~w(accept add_recipe drop_recipe)

  @specs %{
    "shopping.add" => %{
      types: %{
        name: :string,
        category: :string,
        quantity: :decimal,
        unit: :string,
        week_plan_id: :integer
      },
      required: [:name],
      extras: [:validate_name, :validate_optional_quantity, :validate_id_bounds]
    },
    "shopping.check" => %{
      types: %{name: :string, item_id: :integer},
      required: [],
      extras: [:require_selector, :validate_name, :validate_id_bounds]
    },
    "shopping.remove" => %{
      types: %{name: :string, item_id: :integer},
      required: [],
      extras: [:require_selector, :validate_name, :validate_id_bounds]
    },
    "shopping.move_category" => %{
      types: %{name: :string, item_id: :integer, category: :string},
      required: [:category],
      extras: [:require_selector, :validate_name, :validate_id_bounds]
    },
    "recipe.import_url" => %{
      types: %{url: :string},
      required: [:url],
      extras: [:validate_url]
    },
    "recipe.import_photo" => %{
      types: %{upload_id: :string},
      required: [],
      extras: [:validate_upload_id]
    },
    "recipe.discover" => %{
      types: %{query: :string, slot_date: :date, meal_type: :string, source: :string},
      required: [:query],
      extras: [:validate_meal_type, :validate_discovery_source]
    },
    "recipe.create" => %{
      types: %{description: :string},
      required: [:description],
      extras: [:validate_description]
    },
    "recipe.adapt" => %{
      types: %{recipe_id: :integer, query: :string, servings: :integer},
      required: [:servings],
      extras: [:validate_id_bounds, :require_recipe_selector, :validate_servings]
    },
    "recipe.edit" => %{
      types: %{recipe_id: :integer, query: :string, changes: :map},
      required: [:changes],
      extras: [:validate_id_bounds, :require_recipe_selector, :validate_recipe_changes]
    },
    "recipe.split" => %{
      types: %{parent_recipe_id: :integer, query: :string, components: {:array, :map}},
      required: [:components],
      extras: [:validate_id_bounds, :require_parent_selector, :validate_components]
    },
    "recipe.pair" => %{
      types: %{
        recipe_id: :integer,
        query: :string,
        target_type: :string,
        target_id: :integer,
        target_query: :string,
        link_type: :string
      },
      required: [:target_type, :link_type],
      extras: [
        :validate_id_bounds,
        :require_recipe_selector,
        :require_target_selector,
        :validate_target_type,
        :validate_link_type
      ]
    },
    "plan.propose" => %{
      types: %{week_start: :date, slot_overrides: {:array, :map}, apply: :boolean},
      required: [:week_start],
      extras: [:validate_monday, :validate_slot_overrides]
    },
    "plan.approve" => %{
      types: %{week_plan_id: :integer},
      required: [:week_plan_id],
      extras: [:validate_id_bounds]
    },
    "plan.edit_slot" => %{
      types: %{slot_id: :integer, changes: :map},
      required: [:slot_id, :changes],
      extras: [:validate_id_bounds, :validate_slot_changes]
    },
    "plan.waste_resolve" => %{
      types: %{week_plan_id: :integer, resolutions: {:array, :map}},
      required: [:week_plan_id, :resolutions],
      extras: [:validate_id_bounds, :validate_resolutions]
    },
    "availability.set" => %{
      types: %{days: {:array, :string}, slot_types: {:array, :string}, mode: :string},
      required: [:days, :slot_types],
      extras: [:validate_days, :validate_slot_types, :validate_mode]
    },
    "availability.override_week" => %{
      types: %{
        week_start: :date,
        days: {:array, :string},
        slot_types: {:array, :string},
        source: :string,
        override_notes: :string
      },
      required: [:week_start, :days, :slot_types, :source],
      extras: [
        :validate_monday,
        :validate_days,
        :validate_slot_types,
        :validate_source
      ]
    },
    "profile.prefs_capture" => %{
      types: %{message: :string},
      required: [:message],
      extras: [:validate_message]
    },
    "profile.goals_set" => %{
      types: %{
        goal: :string,
        sex: :string,
        age: :integer,
        height_cm: :decimal,
        weight_kg: :decimal,
        target_kcal: :decimal,
        target_protein_g: :decimal,
        target_carbs_g: :decimal,
        target_fat_g: :decimal
      },
      required: [:goal],
      extras: [:validate_goal, :validate_sex, :validate_metrics]
    },
    "qa.general" => %{
      types: %{question: :string},
      required: [:question],
      extras: []
    }
  }

  @doc """
  Validates an intent's entity payload.

  Returns `{:ok, payload}` with normalized values, or `{:error, reason}`. A
  `%Ecto.Changeset{}` reason carries field errors for a clarifying turn.
  """
  @spec validate(String.t(), map()) ::
          {:ok, map()} | {:error, Ecto.Changeset.t() | atom()}
  def validate(intent, payload) when is_binary(intent) and is_map(payload) do
    cond do
      Taxonomy.admin_id?(intent) ->
        {:error, :admin_not_in_chat}

      not Taxonomy.known?(intent) ->
        {:error, :unknown_intent}

      true ->
        case Map.get(@specs, intent) do
          nil -> {:error, :unsupported_intent}
          spec -> run(spec, payload)
        end
    end
  end

  def validate(_intent, _payload), do: {:error, :invalid_payload}

  defp run(spec, payload) do
    changeset =
      {%{}, spec.types}
      |> Ecto.Changeset.cast(payload, Map.keys(spec.types))
      |> Ecto.Changeset.validate_required(spec.required)
      |> apply_extras(spec.extras)

    case Ecto.Changeset.apply_action(changeset, :validate) do
      {:ok, data} -> {:ok, data}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp apply_extras(changeset, extras) do
    Enum.reduce(extras, changeset, fn extra, acc -> apply_extra(acc, extra) end)
  end

  defp apply_extra(changeset, :validate_name) do
    Ecto.Changeset.validate_length(changeset, :name, max: 200)
  end

  defp apply_extra(changeset, :validate_upload_id) do
    Ecto.Changeset.validate_length(changeset, :upload_id, max: 200)
  end

  defp apply_extra(changeset, :validate_message) do
    Ecto.Changeset.validate_length(changeset, :message, max: 2_000)
  end

  defp apply_extra(changeset, :validate_optional_quantity) do
    Ecto.Changeset.validate_number(changeset, :quantity, greater_than: 0)
  end

  defp apply_extra(changeset, :require_selector) do
    if present?(Ecto.Changeset.get_field(changeset, :item_id)) or
         present?(Ecto.Changeset.get_field(changeset, :name)) do
      changeset
    else
      Ecto.Changeset.add_error(changeset, :name, "or item_id is required")
    end
  end

  defp apply_extra(changeset, :require_recipe_selector) do
    if present?(Ecto.Changeset.get_field(changeset, :recipe_id)) or
         present?(Ecto.Changeset.get_field(changeset, :query)) do
      changeset
    else
      Ecto.Changeset.add_error(changeset, :query, "or recipe_id is required")
    end
  end

  defp apply_extra(changeset, :require_parent_selector) do
    if present?(Ecto.Changeset.get_field(changeset, :parent_recipe_id)) or
         present?(Ecto.Changeset.get_field(changeset, :query)) do
      changeset
    else
      Ecto.Changeset.add_error(changeset, :query, "or parent_recipe_id is required")
    end
  end

  defp apply_extra(changeset, :require_target_selector) do
    if present?(Ecto.Changeset.get_field(changeset, :target_id)) or
         present?(Ecto.Changeset.get_field(changeset, :target_query)) do
      changeset
    else
      Ecto.Changeset.add_error(changeset, :target_query, "or target_id is required")
    end
  end

  defp apply_extra(changeset, :validate_description) do
    Ecto.Changeset.validate_length(changeset, :description, min: 3, max: 2_000)
  end

  defp apply_extra(changeset, :validate_servings) do
    Ecto.Changeset.validate_number(changeset, :servings,
      greater_than: 0,
      less_than_or_equal_to: 50
    )
  end

  defp apply_extra(changeset, :validate_url) do
    Ecto.Changeset.validate_change(changeset, :url, fn :url, url ->
      case URI.new(url) do
        {:ok, %URI{scheme: scheme, host: host}}
        when scheme in ["http", "https"] and is_binary(host) and host != "" ->
          []

        _other ->
          [url: "must be an http(s) URL"]
      end
    end)
  end

  defp apply_extra(changeset, :validate_monday) do
    Ecto.Changeset.validate_change(changeset, :week_start, fn :week_start, date ->
      week_start_error(date)
    end)
  end

  defp apply_extra(changeset, :validate_days) do
    changeset
    |> Ecto.Changeset.validate_subset(:days, Week.days())
    |> Ecto.Changeset.validate_length(:days, min: 1)
  end

  defp apply_extra(changeset, :validate_slot_types) do
    changeset
    |> Ecto.Changeset.validate_subset(:slot_types, Week.slot_type_strings())
    |> Ecto.Changeset.validate_length(:slot_types, min: 1)
  end

  defp apply_extra(changeset, :validate_mode) do
    Ecto.Changeset.validate_inclusion(changeset, :mode, ["eat", "cook"])
  end

  defp apply_extra(changeset, :validate_source) do
    Ecto.Changeset.validate_inclusion(changeset, :source, ["planned", "leftover", "skip"])
  end

  defp apply_extra(changeset, :validate_goal) do
    Ecto.Changeset.validate_inclusion(changeset, :goal, ["maintain", "bulk", "cut"])
  end

  defp apply_extra(changeset, :validate_sex) do
    Ecto.Changeset.validate_inclusion(changeset, :sex, ["female", "male"])
  end

  defp apply_extra(changeset, :validate_metrics) do
    changeset
    |> Ecto.Changeset.validate_number(:age,
      greater_than_or_equal_to: 13,
      less_than_or_equal_to: 120
    )
    |> Ecto.Changeset.validate_number(:height_cm,
      greater_than_or_equal_to: 50,
      less_than_or_equal_to: 250
    )
    |> Ecto.Changeset.validate_number(:weight_kg,
      greater_than_or_equal_to: 20,
      less_than_or_equal_to: 400
    )
    |> Ecto.Changeset.validate_number(:target_kcal, greater_than: 0)
    |> Ecto.Changeset.validate_number(:target_protein_g, greater_than_or_equal_to: 0)
    |> Ecto.Changeset.validate_number(:target_carbs_g, greater_than_or_equal_to: 0)
    |> Ecto.Changeset.validate_number(:target_fat_g, greater_than_or_equal_to: 0)
  end

  defp apply_extra(changeset, :validate_meal_type) do
    Ecto.Changeset.validate_inclusion(changeset, :meal_type, Week.slot_type_strings())
  end

  defp apply_extra(changeset, :validate_discovery_source) do
    Ecto.Changeset.validate_inclusion(changeset, :source, ["local", "web"])
  end

  defp apply_extra(changeset, :validate_target_type) do
    Ecto.Changeset.validate_inclusion(changeset, :target_type, ["recipe", "ingredient"])
  end

  defp apply_extra(changeset, :validate_link_type) do
    Ecto.Changeset.validate_inclusion(changeset, :link_type, [
      "component_of",
      "pairing",
      "served_with",
      "substitute"
    ])
  end

  defp apply_extra(changeset, :validate_components) do
    changeset
    |> Ecto.Changeset.validate_length(:components, min: 1)
    |> validate_list_map_keys(:components, @component_keys)
  end

  defp apply_extra(changeset, :validate_resolutions) do
    changeset
    |> Ecto.Changeset.validate_length(:resolutions, min: 1)
    |> validate_list_map_keys(:resolutions, @resolution_keys)
    |> validate_resolution_actions()
  end

  defp apply_extra(changeset, :validate_recipe_changes) do
    validate_map_keys(changeset, :changes, @recipe_change_keys)
  end

  defp apply_extra(changeset, :validate_slot_changes) do
    validate_map_keys(changeset, :changes, @slot_change_keys)
  end

  defp apply_extra(changeset, :validate_slot_overrides) do
    validate_list_map_keys(changeset, :slot_overrides, @slot_override_keys)
  end

  defp apply_extra(changeset, :validate_id_bounds) do
    changeset.types
    |> Map.keys()
    |> Enum.filter(
      &(&1 in [:item_id, :recipe_id, :parent_recipe_id, :slot_id, :week_plan_id, :target_id])
    )
    |> Enum.reduce(changeset, fn field, acc ->
      Ecto.Changeset.validate_number(acc, field,
        greater_than: 0,
        less_than_or_equal_to: @max_id
      )
    end)
  end

  defp validate_map_keys(changeset, field, allowed) do
    Ecto.Changeset.validate_change(changeset, field, fn _, value ->
      if allowed_map?(value, allowed), do: [], else: [{field, "contains unsupported keys"}]
    end)
  end

  defp validate_list_map_keys(changeset, field, allowed) do
    Ecto.Changeset.validate_change(changeset, field, fn _, value ->
      if is_list(value) and Enum.all?(value, &allowed_map?(&1, allowed)) do
        []
      else
        [{field, "contains unsupported keys"}]
      end
    end)
  end

  defp allowed_map?(%{} = map, allowed) do
    Enum.all?(Map.keys(map), fn key -> normalize_key(key) in allowed end)
  end

  defp allowed_map?(_value, _allowed), do: false

  defp validate_resolution_actions(changeset) do
    Ecto.Changeset.validate_change(changeset, :resolutions, fn _, value ->
      if is_list(value) and Enum.all?(value, &valid_resolution?/1) do
        []
      else
        [resolutions: "has an unknown action"]
      end
    end)
  end

  defp valid_resolution?(%{} = resolution) do
    action = Map.get(resolution, "action") || Map.get(resolution, :action)
    normalize_key(action) in @resolution_actions
  end

  defp valid_resolution?(_resolution), do: false

  defp normalize_key(key) when is_atom(key), do: Atom.to_string(key)
  defp normalize_key(key) when is_binary(key), do: key
  defp normalize_key(_key), do: ""

  defp week_start_error(%Date{} = date) do
    if Week.start?(date), do: [], else: [week_start: "must be a Sunday"]
  end

  defp week_start_error(_date), do: []

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_value), do: true
end
