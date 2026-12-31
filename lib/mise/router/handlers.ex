defmodule Mise.Router.Handlers do
  @moduledoc """
  The production commit handlers for the chat router.

  One module owns every typed handler the household chat may commit. Each one:

    1. re-reads the actor (`Mise.Accounts.get_user/1`): a socket that survives a
       deleted user never writes;
    2. re-reads the live row it is about (plan, slot, item): a validated action
       is "could be executed", not "is allowed";
    3. calls the owning context's public function; no handler writes another
       context's table;
    4. returns a `%Mise.Router.Handlers.Result{}` the surface renders.

  ## Plan propose is a value, approval is a gate

  `plan.propose` never writes slots. It returns the proposal plus a preview, and
  the surface holds the `%Mise.Planner.Proposal{}` server-side. A confirmation
  turn (or the card's *Apply* button) calls `apply_proposal/2`, which re-reads the
  plan and goes through `Mise.Planner.apply/3`. Approval is a separate action:
  `plan.approve` calls `Mise.Planner.approve/2`, so the readiness and
  perishable-waste gates still apply. A plan shown in chat is never approved by
  being shown.

  ## Shopping

  Chat-added items use the manual path (`:manual`), so reconciliation never
  touches them. `shopping.check` uses the compare-and-set toggle, it checks an
  unchecked row and reports an already-bought row instead of unchecking it.
  Plan-generated rows are check-only: removing or re-categorising one clarifies,
  because the next `sync_for_plan/1` would re-create or revert it.

  ## Unimplemented intents

  `map/0` registers only the intents this module implements. Anything else
  resolves to no handler and the pipeline clarifies with `:handler_unavailable`,
  preserving the "no LLM writes" guarantee for intents without a validated
  commit path.
  """

  alias Mise.Accounts
  alias Mise.Accounts.User
  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.Llm
  alias Mise.Nutrition
  alias Mise.Planner
  alias Mise.Planner.Waste
  alias Mise.Planning
  alias Mise.Planning.PreferenceCapture
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Recipes.{Recipe, RecipeLink, UrlGuard}
  alias Mise.Router.Action
  alias Mise.Router.Handlers.Result
  alias Mise.ShoppingList
  alias Mise.ShoppingList.Item
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  @handled ~w(
    recipe.discover recipe.create recipe.adapt recipe.import_url recipe.import_photo
    recipe.edit recipe.split recipe.pair
    plan.propose plan.approve plan.edit_slot plan.waste_resolve
    availability.set availability.override_week
    profile.prefs_capture profile.goals_set
    shopping.add shopping.check shopping.remove shopping.move_category
  )

  @doc """
  The handler map for `Mise.Router.handle/2`'s `ctx[:handlers]`.

  Only implemented intents appear. `:default` is deliberately absent so an
  unimplemented intent clarifies instead of reaching an unowned write.
  """
  def map, do: Map.new(@handled, &{&1, __MODULE__})

  @doc "Dispatches one validated action. Unknown intents clarify."
  def commit(%Action{intent: "recipe.discover"} = action, ctx), do: recipe_discover(action, ctx)
  def commit(%Action{intent: "recipe.create"} = action, ctx), do: recipe_create(action, ctx)
  def commit(%Action{intent: "recipe.adapt"} = action, ctx), do: recipe_adapt(action, ctx)

  def commit(%Action{intent: "recipe.import_url"} = action, _ctx),
    do: recipe_import_url(action)

  def commit(%Action{intent: "recipe.import_photo"} = action, _ctx),
    do: recipe_import_photo(action)

  def commit(%Action{intent: "recipe.edit"} = action, ctx), do: recipe_edit(action, ctx)
  def commit(%Action{intent: "recipe.split"} = action, ctx), do: recipe_split(action, ctx)
  def commit(%Action{intent: "recipe.pair"} = action, ctx), do: recipe_pair(action, ctx)

  def commit(%Action{intent: "plan.propose"} = action, ctx), do: plan_propose(action, ctx)
  def commit(%Action{intent: "plan.approve"} = action, ctx), do: plan_approve(action, ctx)
  def commit(%Action{intent: "plan.edit_slot"} = action, ctx), do: plan_edit_slot(action, ctx)

  def commit(%Action{intent: "plan.waste_resolve"} = action, ctx),
    do: plan_waste_resolve(action, ctx)

  def commit(%Action{intent: "availability.set"} = action, ctx), do: availability_set(action, ctx)

  def commit(%Action{intent: "availability.override_week"} = action, ctx),
    do: availability_override(action, ctx)

  def commit(%Action{intent: "profile.prefs_capture"} = action, ctx),
    do: profile_prefs_capture(action, ctx)

  def commit(%Action{intent: "profile.goals_set"} = action, ctx),
    do: profile_goals_set(action, ctx)

  def commit(%Action{intent: "shopping.add"} = action, ctx), do: shopping_add(action, ctx)
  def commit(%Action{intent: "shopping.check"} = action, ctx), do: shopping_check(action, ctx)
  def commit(%Action{intent: "shopping.remove"} = action, ctx), do: shopping_remove(action, ctx)

  def commit(%Action{intent: "shopping.move_category"} = action, ctx),
    do: shopping_move_category(action, ctx)

  def commit(_action, _ctx), do: {:clarify, :handler_unavailable}

  @doc """
  Applies a server-held proposal after re-authorizing `actor`.

  Used by the proposal card's *Apply* action and by the confirmation turn. The
  proposal must be the one built for a live plan; `Planner.apply/3` then checks
  the slot ids and writes atomically. The derived shopping list is reconciled
  after a successful write, because slot writes revoke approval.
  """
  def apply_proposal(%Planner.Proposal{} = proposal, %User{} = actor) do
    with {:ok, actor} <- reauthorize(actor),
         {:ok, week_plan} <- live_plan(proposal.week_plan_id) do
      case Planner.apply(week_plan, proposal, actor) do
        {:ok, updated} ->
          {:ok,
           %Result{
             kind: :plan_applied,
             data: %{
               week_plan_id: week_plan.id,
               week_start: week_plan.week_start_date,
               updated: updated,
               shopping: sync_shopping(week_plan),
               blockers: block_count(week_plan)
             }
           }}

        {:error, :plan_mismatch} ->
          {:clarify, :stale_proposal}

        {:error, :foreign_slot} ->
          {:clarify, :stale_proposal}

        {:error, _reason} ->
          {:clarify, :apply_failed}
      end
    end
  end

  def apply_proposal(_proposal, _actor), do: {:clarify, :stale_proposal}

  # ---------------------------------------------------------------------------
  # recipe.create
  # ---------------------------------------------------------------------------

  defp recipe_create(%Action{payload: %{description: description}} = action, ctx) do
    with {:ok, actor} <- authorize(ctx) do
      context = %{
        show_nutrition: actor.show_nutrition,
        input: description,
        trace_id: action.trace_id
      }

      case Llm.propose("recipe.draft", context) do
        {:ok, proposal} ->
          draft = Map.drop(proposal.payload, [:confidence])

          {:ok,
           %Result{
             kind: :recipe_draft,
             value: draft,
             data: %{draft: draft, title: draft[:title]}
           }}

        {:blocked, _reason} ->
          {:clarify, :nutrition_blocked}

        {:clarify, reason} ->
          {:clarify, {:recipe_draft_unavailable, reason}}

        {:error, reason} ->
          {:clarify, {:recipe_draft_unavailable, reason}}
      end
    end
  end

  @doc "Commits a reviewed chat recipe draft through the typed recipe boundary."
  def save_recipe_draft(%{} = draft, %User{} = actor) do
    with {:ok, actor} <- reauthorize(actor) do
      attrs =
        draft
        |> Map.take([
          :title,
          :role,
          :cuisine,
          :main_protein,
          :servings,
          :prep_minutes,
          :cook_minutes,
          :active_minutes,
          :instructions,
          :raw_ingredients
        ])
        |> Map.new(fn {key, value} -> {key, value} end)

      case Mise.Recipes.create_recipe(attrs, actor) do
        {:ok, recipe} ->
          {:ok,
           %Result{
             kind: :recipe_created,
             data: %{recipe_id: recipe.id, title: recipe.title}
           }}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:clarify, {:invalid_action, changeset}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def save_recipe_draft(_draft, _actor), do: {:clarify, :recipe_draft_invalid}

  # ---------------------------------------------------------------------------
  # recipe.discover
  # ---------------------------------------------------------------------------

  @recipe_stopwords ~w(
    a an the me my i we want need find suggest recommend give show something some
    for with using recipe recipes please can could make cook dinner lunch breakfast
    quick fast easy different new variety change that won t wont take too long
    should what eat
  )

  defp recipe_discover(%Action{payload: payload} = action, ctx) do
    case payload[:source] do
      "web" -> web_recipe_discover(payload, action, ctx)
      _local -> local_recipe_discover(payload, ctx)
    end
  end

  defp local_recipe_discover(payload, ctx) do
    raw_query = payload.query || ""
    query = recipe_query(raw_query)
    max_minutes = quick_request_max_minutes(raw_query)
    different? = Regex.match?(~r/\b(?:different|new|variety|change)\b/iu, raw_query)
    recipes = discover_recipes(query, max_minutes, different?)

    if recipes == [] do
      {:clarify, :no_recipe_matches}
    else
      show_nutrition = Map.get(ctx, :show_nutrition, false)

      summaries =
        RecipesApi.rating_summaries(Enum.map(recipes, & &1.id), show_nutrition: show_nutrition)

      recipes =
        Enum.sort_by(recipes, fn recipe ->
          rating = Map.get(summaries, recipe.id)
          {rating_sort_key(rating), -recipe.id}
        end)

      {:ok,
       %Result{
         kind: :recipe_matches,
         data: %{
           query: query,
           recipes:
             Enum.map(recipes, fn recipe ->
               recipe_summary(recipe)
               |> maybe_put_rating_summary(Map.get(summaries, recipe.id))
             end)
         }
       }}
    end
  end

  defp rating_sort_key(%{count: count, average: average, praise_count: praise}) when count > 0,
    do: -(average * 10.0 + praise * 2.5)

  defp rating_sort_key(_summary), do: 0.0

  defp maybe_put_rating_summary(summary, %{count: count, average: average} = rating)
       when count > 0 do
    Map.merge(summary, %{
      rating_average: average,
      rating_count: count,
      praise_count: rating.praise_count
    })
  end

  defp maybe_put_rating_summary(summary, _rating), do: summary

  # Web discovery is a read-only suggestion. The model proposes URLs; the
  # handler validates them as public http(s) links and writes nothing. Fetching
  # and parsing happen only after the user opens the import review page.
  defp web_recipe_discover(payload, action, ctx) do
    with {:ok, actor} <- authorize(ctx) do
      context = %{
        show_nutrition: actor.show_nutrition,
        input: payload.query,
        trace_id: action.trace_id
      }

      case Llm.propose("recipe.web_discover", context) do
        {:ok, %{payload: %{candidates: candidates}}} ->
          web_result(payload.query, candidates)

        {:blocked, _reason} ->
          {:clarify, :nutrition_blocked}

        {:clarify, _reason} ->
          {:clarify, :no_web_matches}

        {:error, _reason} ->
          {:clarify, :web_discovery_unavailable}
      end
    end
  end

  defp web_result(query, candidates) do
    candidates =
      candidates
      |> Enum.filter(&valid_web_candidate?/1)
      |> Enum.take(3)

    case candidates do
      [] ->
        {:clarify, :no_web_matches}

      candidates ->
        {:ok,
         %Result{
           kind: :web_recipe_matches,
           data: %{query: query, candidates: candidates}
         }}
    end
  end

  defp valid_web_candidate?(%{url: url, title: title})
       when is_binary(url) and is_binary(title) and title != "" do
    match?({:ok, _uri}, UrlGuard.validate(url))
  end

  defp valid_web_candidate?(_candidate), do: false

  defp discover_recipes("", max_minutes, different?) do
    RecipesApi.list_recipes()
    |> filter_discovery(max_minutes, different?)
    |> Enum.take(5)
  end

  defp discover_recipes(query, max_minutes, different?) do
    RecipesApi.search_recipes(query, limit: 25)
    |> filter_discovery(max_minutes, different?)
    |> Enum.take(5)
  end

  defp filter_discovery(recipes, max_minutes, different?) do
    recent_cutoff = Date.add(Date.utc_today(), -7)

    recipes
    |> Enum.filter(fn recipe ->
      (is_nil(max_minutes) or Recipe.elapsed_minutes(recipe) <= max_minutes) and
        (not different? or is_nil(recipe.last_cooked_on) or
           Date.compare(recipe.last_cooked_on, recent_cutoff) == :lt)
    end)
  end

  defp quick_request_max_minutes(text) do
    cond do
      match = Regex.run(~r/under\s+(\d+)\s*(?:min|minutes)?/iu, text) ->
        [_, n] = match
        String.to_integer(n)

      Regex.match?(
        ~r/\b(?:quick|fast|won'?t\s+take\s+(?:too\s+)?long|not\s+too\s+long|speedy|easy)\b/iu,
        text
      ) ->
        30

      true ->
        nil
    end
  end

  defp recipe_query(text) when is_binary(text) do
    terms =
      text
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}\s-]/u, " ")
      |> String.split()
      |> Enum.reject(&(&1 in @recipe_stopwords))
      |> Enum.uniq()

    case terms do
      [] -> ""
      terms -> Enum.join(terms, " ")
    end
  end

  defp recipe_summary(%Recipe{} = recipe) do
    %{
      id: recipe.id,
      title: recipe.title,
      slug: recipe.slug,
      cuisine: recipe.cuisine,
      minutes: Recipe.elapsed_minutes(recipe),
      servings: recipe.servings
    }
  end

  # ---------------------------------------------------------------------------
  # recipe.adapt
  #
  # Read-only scaling. The card shows scaled amounts and writes nothing; the
  # recipe page stays the place to save a different serving count.
  # ---------------------------------------------------------------------------

  @adapt_stopwords ~w(
    please scale adapt resize the a an this that recipe recipes to for servings
    serving portions portion people eaters make
  )

  defp recipe_adapt(%Action{payload: payload}, ctx) do
    with {:ok, _actor} <- authorize(ctx),
         {:ok, recipe} <- resolve_adapt_recipe(payload),
         {:ok, base} <- base_servings(recipe) do
      scaled_recipe(recipe, base, payload.servings)
    end
  end

  defp resolve_adapt_recipe(%{recipe_id: id}) when is_integer(id) do
    case RecipesApi.get_recipe(id) do
      %Recipe{} = recipe -> {:ok, recipe}
      nil -> {:clarify, :no_recipe_matches}
    end
  end

  defp resolve_adapt_recipe(%{query: query}) when is_binary(query) do
    query = adapt_query(query)

    case RecipesApi.search_recipes(query, limit: 2) do
      [] -> {:clarify, :no_recipe_matches}
      [recipe] -> {:ok, recipe}
      recipes -> {:clarify, {:ambiguous_recipe, Enum.map(recipes, & &1.title)}}
    end
  end

  defp resolve_adapt_recipe(_payload), do: {:clarify, :recipe_required}

  defp adapt_query(text) do
    text
    |> String.downcase()
    |> String.replace(~r/\b(?:to|for)\s+\d+\b/u, " ")
    |> String.replace(~r/[^\p{L}\p{N}\s-]/u, " ")
    |> String.split()
    |> Enum.reject(&(&1 in @adapt_stopwords))
    |> Enum.join(" ")
  end

  defp base_servings(%Recipe{servings: base}) when is_integer(base) and base > 0, do: {:ok, base}
  defp base_servings(_recipe), do: {:clarify, :recipe_servings_unknown}

  defp scaled_recipe(recipe, base, target) do
    factor = Decimal.div(Decimal.new(target), Decimal.new(base))

    rows =
      recipe
      |> RecipesApi.core_ingredients()
      |> Enum.map(&scaled_row(&1, factor))

    {:ok,
     %Result{
       kind: :recipe_adapted,
       data: %{
         recipe_id: recipe.id,
         title: recipe.title,
         base_servings: base,
         target_servings: target,
         rows: rows
       }
     }}
  end

  defp scaled_row(line, factor) do
    %{
      name: scaled_name(line),
      quantity: scaled_quantity(line.quantity, factor),
      unit: line.unit,
      notes: line.notes
    }
  end

  defp scaled_name(%{ingredient: %{canonical_name: name}}), do: name
  defp scaled_name(%{raw_text: raw_text}), do: raw_text

  defp scaled_quantity(nil, _factor), do: nil

  defp scaled_quantity(quantity, factor) do
    quantity
    |> Decimal.mult(factor)
    |> Decimal.round(2)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  # ---------------------------------------------------------------------------
  # recipe.import_url / recipe.import_photo
  #
  # Chat cannot attach a file or fetch a page. These handlers validate the
  # request and hand the user a link into the import review, where the existing
  # fetch, parse, review and commit steps run.
  # ---------------------------------------------------------------------------

  defp recipe_import_url(%Action{payload: payload}) do
    case UrlGuard.validate(payload.url) do
      {:ok, _uri} ->
        {:ok, %Result{kind: :import_url_ready, data: %{url: payload.url}}}

      {:error, reason} ->
        {:clarify, {:recipe_url_rejected, reason}}
    end
  end

  defp recipe_import_photo(_action), do: {:ok, %Result{kind: :import_photo_ready, data: %{}}}

  # ---------------------------------------------------------------------------
  # recipe.edit / recipe.split / recipe.pair
  #
  # Edits, splits and links are typed writes through the Recipes context. Chat
  # resolves a name to exactly one live recipe; an ambiguous or missing name
  # clarifies instead of picking one.
  # ---------------------------------------------------------------------------

  defp recipe_edit(%Action{payload: payload}, ctx) do
    with {:ok, _actor} <- authorize(ctx),
         {:ok, recipe} <- resolve_live_recipe(payload) do
      changes = normalize_recipe_changes(payload.changes)

      case RecipesApi.update_recipe(recipe, changes) do
        {:ok, updated} ->
          {:ok,
           %Result{
             kind: :recipe_updated,
             data: %{
               recipe_id: updated.id,
               title: updated.title,
               fields: Enum.map(Map.keys(changes), &to_string/1)
             }
           }}

        {:error, %Ecto.Changeset{}} ->
          {:clarify, :recipe_edit_invalid}

        {:error, _reason} ->
          {:clarify, :recipe_edit_failed}
      end
    end
  end

  defp recipe_pair(%Action{payload: payload}, ctx) do
    with {:ok, _actor} <- authorize(ctx),
         {:ok, recipe} <- resolve_live_recipe(payload),
         {:ok, to_type} <- link_to_type(payload.target_type),
         {:ok, link_type} <- recommendation_link_type(payload.link_type),
         {:ok, target} <- resolve_link_target(payload, to_type) do
      attrs = %{to_type: to_type, to_id: target.id, link_type: link_type}

      case RecipesApi.add_link(recipe, attrs) do
        {:ok, _link} ->
          {:ok,
           %Result{
             kind: :recipe_paired,
             data: %{
               recipe_id: recipe.id,
               recipe_title: recipe.title,
               target_title: link_target_name(target),
               link_label: link_label(link_type)
             }
           }}

        {:error, :self_link} ->
          {:clarify, :recipe_pair_self}

        {:error, %Ecto.Changeset{}} ->
          {:clarify, :recipe_pair_invalid}

        {:error, _reason} ->
          {:clarify, :recipe_pair_failed}
      end
    end
  end

  defp recipe_split(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, parent} <- resolve_live_recipe(payload),
         {:ok, components} <- normalize_components(payload.components) do
      case RecipesApi.split_recipe(parent, components, actor) do
        {:ok, children} ->
          {:ok,
           %Result{
             kind: :recipe_split,
             data: %{
               recipe_id: parent.id,
               parent_title: parent.title,
               components: Enum.map(children, & &1.title)
             }
           }}

        {:error, %Ecto.Changeset{}} ->
          {:clarify, :recipe_split_invalid}

        {:error, _reason} ->
          {:clarify, :recipe_split_failed}
      end
    end
  end

  defp resolve_live_recipe(%{recipe_id: id}) when is_integer(id) do
    case RecipesApi.get_recipe(id) do
      %Recipe{} = recipe -> {:ok, recipe}
      nil -> {:clarify, :no_recipe_matches}
    end
  end

  defp resolve_live_recipe(%{query: query}) when is_binary(query), do: resolve_recipe_query(query)
  defp resolve_live_recipe(_payload), do: {:clarify, :recipe_required}

  defp resolve_recipe_query(query) do
    case RecipesApi.search_recipes(recipe_lookup_query(query), limit: 2) do
      [] -> {:clarify, :no_recipe_matches}
      [recipe] -> {:ok, recipe}
      recipes -> {:clarify, {:ambiguous_recipe, Enum.map(recipes, & &1.title)}}
    end
  end

  @recipe_lookup_stopwords ~w(the a an recipe recipes please)

  defp recipe_lookup_query(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}\s-]/u, " ")
    |> String.split()
    |> Enum.reject(&(&1 in @recipe_lookup_stopwords))
    |> Enum.join(" ")
  end

  defp normalize_recipe_changes(changes) when is_map(changes) do
    Map.new(changes, fn
      {key, value} when is_binary(key) -> {String.to_existing_atom(key), value}
      {key, value} -> {key, value}
    end)
  end

  defp link_to_type(value) do
    case Enum.find(RecipeLink.to_types(), &(Atom.to_string(&1) == value)) do
      nil -> {:clarify, :unsupported_link_target}
      type -> {:ok, type}
    end
  end

  defp recommendation_link_type(value) do
    case Enum.find(RecipeLink.recommendation_types(), &(Atom.to_string(&1) == value)) do
      nil -> {:clarify, :unsupported_link_type}
      type -> {:ok, type}
    end
  end

  defp resolve_link_target(%{target_id: id}, :recipe) when is_integer(id) do
    case RecipesApi.get_recipe(id) do
      %Recipe{} = recipe -> {:ok, recipe}
      nil -> {:clarify, :no_recipe_matches}
    end
  end

  defp resolve_link_target(%{target_query: query}, :recipe) when is_binary(query),
    do: resolve_recipe_query(query)

  defp resolve_link_target(%{target_id: id}, :ingredient) when is_integer(id) do
    case Ingredients.get_ingredient(id) do
      %Ingredient{} = ingredient -> {:ok, ingredient}
      nil -> {:clarify, :no_ingredient_matches}
    end
  end

  defp resolve_link_target(%{target_query: query}, :ingredient) when is_binary(query) do
    case Ingredients.get_by_name(query) do
      %Ingredient{} = ingredient -> {:ok, ingredient}
      nil -> {:clarify, :no_ingredient_matches}
    end
  end

  defp resolve_link_target(_payload, _to_type), do: {:clarify, :link_target_required}

  defp link_target_name(%Recipe{title: title}), do: title
  defp link_target_name(%Ingredient{canonical_name: name}), do: name

  defp link_label(:pairing), do: "paired with"
  defp link_label(:served_with), do: "served with"
  defp link_label(:substitute), do: "a substitute for"

  defp normalize_components(components) when is_list(components) and components != [] do
    components
    |> Enum.reduce_while({:ok, []}, fn component, {:ok, acc} ->
      case normalize_component(component) do
        {:ok, attrs} -> {:cont, {:ok, [attrs | acc]}}
        {:error, _reason} -> {:halt, {:clarify, :invalid_split_components}}
      end
    end)
    |> case do
      {:ok, attrs} -> {:ok, Enum.reverse(attrs)}
      other -> other
    end
  end

  defp normalize_components(_components), do: {:clarify, :invalid_split_components}

  defp normalize_component(component) do
    title = field(component, :title)
    role = field(component, :role) || "component"

    with title when is_binary(title) <- title,
         true <- String.trim(title) != "",
         {:ok, role} <- component_role(role) do
      attrs = %{title: String.trim(title), role: role}
      {:ok, put_component_content(attrs, component)}
    else
      _other -> {:error, :invalid_component}
    end
  end

  defp component_role(value) do
    case Enum.find(Recipe.roles(), &(Atom.to_string(&1) == value)) do
      nil -> {:error, :invalid_role}
      role -> {:ok, role}
    end
  end

  defp put_component_content(attrs, component) do
    attrs
    |> maybe_put_component(:servings, field(component, :servings))
    |> maybe_put_component(:instructions, field(component, :instructions))
    |> maybe_put_component(:raw_ingredients, field(component, :raw_ingredients))
  end

  defp maybe_put_component(attrs, _key, nil), do: attrs
  defp maybe_put_component(attrs, key, value), do: Map.put(attrs, key, value)

  # ---------------------------------------------------------------------------
  # plan.propose
  # ---------------------------------------------------------------------------

  defp plan_propose(%Action{payload: payload, source: source}, ctx) do
    with {:ok, actor} <- authorize(ctx) do
      cond do
        # Only a deterministic confirmation may apply a held proposal. A model
        # classified turn can propose work but cannot trigger the apply write;
        # the validator would allow the flag, so gate it here.
        payload[:apply] == true and source != :rule ->
          {:clarify, :apply_needs_confirmation}

        payload[:apply] == true ->
          apply_pending(ctx, actor)

        payload[:slot_overrides] not in [nil, []] ->
          # Slot overrides are a slot write with their own validation. This wave
          # does not implement them; never pretend they were applied.
          {:clarify, :slot_overrides_unsupported}

        true ->
          build_proposal(payload, actor)
      end
    end
  end

  defp build_proposal(%{week_start: %Date{} = week_start}, actor) do
    with {:ok, week_plan} <- live_or_start_week(week_start) do
      case Planner.propose(week_plan, show_nutrition: actor.show_nutrition) do
        {:ok, proposal} ->
          {:ok,
           %Result{
             kind: :plan_proposal,
             data: proposal_preview(proposal, week_plan),
             value: proposal
           }}

        {:error, :no_candidates} ->
          {:clarify, :no_recipes_to_plan}

        {:error, _reason} ->
          {:clarify, :proposal_failed}
      end
    end
  end

  defp build_proposal(_payload, _actor), do: {:clarify, :week_start_required}

  defp apply_pending(ctx, actor) do
    case Map.get(ctx, :pending_proposal) do
      %Planner.Proposal{} = proposal -> apply_proposal(proposal, actor)
      _none -> {:clarify, :no_pending_proposal}
    end
  end

  # Starting a week generates slots, which revokes any approval. The derived
  # shopping list must be reconciled for the same reason the LiveView does it.
  defp live_or_start_week(%Date{} = week_start) do
    case WeekPlans.get_week_plan_by_week_start(week_start) do
      %WeekPlans.WeekPlan{} = week_plan ->
        {:ok, week_plan}

      nil ->
        case WeekPlans.ensure_week(week_start) do
          {:ok, week_plan} ->
            sync_shopping(week_plan)
            {:ok, week_plan}

          {:error, _reason} ->
            {:clarify, :week_start_failed}
        end
    end
  end

  defp proposal_preview(%Planner.Proposal{} = proposal, week_plan) do
    proposed = proposal.selection.proposed_slots
    planned = Enum.filter(proposed, &(&1.source == :planned and not is_nil(&1.recipe_id)))
    recipes = RecipesApi.get_recipes(Enum.map(planned, & &1.recipe_id))

    leftovers =
      proposed
      |> Enum.filter(&(not is_nil(&1.leftover_of_slot_id)))
      |> Enum.frequencies_by(& &1.leftover_of_slot_id)

    meals =
      planned
      |> Enum.group_by(&{&1.date, &1.slot_type})
      |> Enum.sort_by(fn {{date, slot_type}, _slots} ->
        {Date.to_iso8601(date), Week.meal_index(slot_type)}
      end)
      |> Enum.map(fn {{date, slot_type}, slots} ->
        slot = Enum.min_by(slots, & &1.id)

        %{
          date: date,
          label: Week.slot_label(slot_type),
          dish: recipe_title(recipes, slot.recipe_id),
          eaters: length(slots) + Map.get(leftovers, slot.id, 0),
          portions: length(slots) + Map.get(leftovers, slot.id, 0)
        }
      end)

    %{
      week_plan_id: week_plan.id,
      week_start: week_plan.week_start_date,
      meals: meals,
      waste_g: proposal.audit.waste_g,
      surplus_portions: proposal.audit.surplus_portions,
      blocking: length(proposal.audit.blocking)
    }
  end

  defp recipe_title(_recipes, nil), do: nil

  defp recipe_title(recipes, recipe_id) do
    case Map.get(recipes, recipe_id) do
      nil -> nil
      recipe -> recipe.title
    end
  end

  # ---------------------------------------------------------------------------
  # plan.approve
  # ---------------------------------------------------------------------------

  defp plan_approve(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, week_plan} <- live_plan(payload.week_plan_id) do
      case Planner.approve(week_plan, actor) do
        {:ok, approved} ->
          {:ok,
           %Result{
             kind: :plan_approved,
             data: %{
               week_plan_id: approved.id,
               week_start: approved.week_start_date,
               approved_by: actor.display_name,
               shopping: sync_shopping(approved)
             }
           }}

        {:error, {:blocked, blockers}} ->
          {:clarify, {:approval_blocked, blocker_rows(blockers)}}

        {:error, :forbidden} ->
          {:error, :forbidden}

        {:error, _reason} ->
          {:clarify, :approval_failed}
      end
    end
  end

  defp blocker_rows(blockers) when is_list(blockers) do
    Enum.map(blockers, &blocker_row/1)
  end

  defp blocker_row({:slot, %Slot{} = slot, reason}) do
    %{
      kind: :readiness,
      message:
        "#{Calendar.strftime(slot.date, "%a %d %b")} · #{Week.slot_label(slot.slot_type)}: " <>
          readiness_reason(reason)
    }
  end

  defp blocker_row({:waste, %Waste.Entry{} = entry}) do
    %{kind: :waste, fingerprint: entry.fingerprint, message: entry.message}
  end

  defp blocker_row({:week_plan, :no_slots}) do
    %{kind: :week_plan, message: "No meal slots are planned for this week yet."}
  end

  defp blocker_row({:audit, _reason}) do
    %{kind: :audit, message: "The waste audit could not be read. Open the planner page."}
  end

  defp blocker_row(_blocker) do
    %{kind: :other, message: "The plan still has an unresolved approval blocker."}
  end

  defp readiness_reason(:no_cook), do: "no cook assigned"
  defp readiness_reason(:no_recipe), do: "no recipe assigned"
  defp readiness_reason(:no_leftover_source), do: "leftover source is missing"
  defp readiness_reason(:leftover_source_without_recipe), do: "leftover source has no recipe"
  defp readiness_reason(_reason), do: "needs attention"

  # ---------------------------------------------------------------------------
  # plan.edit_slot
  # ---------------------------------------------------------------------------

  defp plan_edit_slot(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, slot} <- live_slot(payload.slot_id),
         :ok <- WeekPlans.authorize_slot_edit(slot, actor) do
      # Approval is a claim about a slot set; read it before the write so the
      # card can say whether it was actually cleared.
      cleared? =
        slot.week_plan_id
        |> WeekPlans.get_week_plan()
        |> WeekPlans.approved?()

      case WeekPlans.update_slot(slot, payload.changes) do
        {:ok, updated} ->
          {:ok,
           %Result{
             kind: :slot_updated,
             data: %{
               slot_id: updated.id,
               week_plan_id: updated.week_plan_id,
               week_start: Week.start(updated.date),
               date: updated.date,
               label: Week.slot_label(updated.slot_type),
               approval_cleared: cleared?,
               shopping: sync_shopping(updated.week_plan_id)
             }
           }}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset}

        {:error, :stale_reference} ->
          {:clarify, :stale_slot_reference}
      end
    else
      {:error, :forbidden} -> {:error, :forbidden}
      {:error, :not_found} -> {:clarify, :slot_not_found}
    end
  end

  # ---------------------------------------------------------------------------
  # plan.waste_resolve
  # ---------------------------------------------------------------------------

  defp plan_waste_resolve(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, week_plan} <- live_plan(payload.week_plan_id),
         {:ok, blocking} <- live_blocking(week_plan),
         {:ok, resolutions} <- resolve_accepts(payload.resolutions, blocking),
         {:ok, accepted} <- acknowledge_all(week_plan, resolutions, actor) do
      {:ok,
       %Result{
         kind: :waste_resolved,
         data: %{
           week_plan_id: week_plan.id,
           accepted: accepted,
           remaining: block_count(week_plan)
         }
       }}
    end
  end

  defp live_blocking(week_plan) do
    case Planner.audit(week_plan) do
      {:ok, audit} -> {:ok, audit.blocking}
      {:error, _reason} -> {:clarify, :audit_unavailable}
    end
  end

  defp resolve_accepts(resolutions, blocking) when is_list(resolutions) do
    Enum.reduce_while(resolutions, {:ok, []}, fn resolution, {:ok, acc} ->
      case resolve_accept(resolution, blocking) do
        {:ok, rows} -> {:cont, {:ok, acc ++ rows}}
        {:clarify, reason} -> {:halt, {:clarify, reason}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.uniq_by(rows, fn {entry, _reason} -> entry.fingerprint end)}
      other -> other
    end
  end

  defp resolve_accepts(_resolutions, _blocking), do: {:clarify, :no_waste_resolution}

  # Only `accept` has an owning context function. `add_recipe` and `drop_recipe`
  # would be plan edits; refusing is honest, silently ignoring would not be.
  defp resolve_accept(resolution, blocking) do
    case resolution_action(resolution) do
      "accept" -> accept_rows(resolution, blocking)
      other -> {:clarify, {:unsupported_waste_resolution, other}}
    end
  end

  defp accept_rows(resolution, blocking) do
    reason = field(resolution, :reason)
    slot_id = field(resolution, :slot_id)
    ingredient_id = field(resolution, :ingredient_id)
    targets = Enum.filter(blocking, &target_matches?(&1, slot_id, ingredient_id))

    with :ok <- require_reason(reason),
         :ok <- require_targets(targets),
         :ok <- require_specific_target(slot_id, ingredient_id, blocking) do
      {:ok, Enum.map(targets, &{&1, reason})}
    end
  end

  defp require_reason(reason) do
    if blank?(reason), do: {:clarify, :waste_reason_required}, else: :ok
  end

  defp require_targets([]), do: {:clarify, :waste_row_not_blocking}
  defp require_targets(_targets), do: :ok

  # A blanket "accept the waste" is only safe when one row is left; with
  # several, show the panel instead of accepting rows the user never saw.
  defp require_specific_target(nil, nil, blocking) when length(blocking) > 1 do
    {:clarify, {:ambiguous_waste, blocker_rows(Enum.map(blocking, &{:waste, &1}))}}
  end

  defp require_specific_target(_slot_id, _ingredient_id, _blocking), do: :ok

  defp field(map, key) do
    Map.get(map, to_string(key)) || Map.get(map, key)
  end

  defp target_matches?(_entry, nil, nil), do: true
  defp target_matches?(entry, slot_id, nil), do: entry.producer_slot_id == slot_id

  defp target_matches?(entry, nil, ingredient_id),
    do: entry.ingredient_id == ingredient_id

  defp target_matches?(entry, slot_id, ingredient_id) do
    entry.producer_slot_id == slot_id and entry.ingredient_id == ingredient_id
  end

  defp acknowledge_all(week_plan, resolutions, actor) do
    Enum.reduce_while(resolutions, {:ok, 0}, fn {entry, reason}, {:ok, count} ->
      case Planner.acknowledge_waste(week_plan, entry.fingerprint, actor, reason) do
        {:ok, _acknowledgement} ->
          {:cont, {:ok, count + 1}}

        # A concurrent acceptance already resolved the row. That is the desired
        # outcome, not a failure; keep going so the rest of the batch lands.
        {:error, :not_blocking} ->
          {:cont, {:ok, count}}

        {:error, :reason_required} ->
          {:halt, {:clarify, :waste_reason_required}}

        {:error, :forbidden} ->
          {:halt, {:error, :forbidden}}

        {:error, _reason} ->
          # Earlier rows in this batch may already be inserted.
          {:halt, {:clarify, :waste_resolution_partial}}
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # availability.set / availability.override_week
  #
  # Chat treats availability as a change to the current week's plan, not to the
  # profile defaults. The profile page stays the place for defaults; a per-week
  # deviation never writes back to it.
  # ---------------------------------------------------------------------------

  defp availability_set(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, week_plan} <- current_week_plan() do
      selections =
        for day <- payload.days, slot_type <- slot_types(payload.slot_types) do
          {Week.date_for(week_plan.week_start_date, day), slot_type, actor.id}
        end

      case WeekPlans.add_slots(week_plan, selections) do
        {:ok, added} ->
          {:ok,
           %Result{
             kind: :availability_set,
             data: %{
               week_plan_id: week_plan.id,
               week_start: week_plan.week_start_date,
               days: day_rows(week_plan, payload.days),
               meals: meal_labels(payload.slot_types),
               added: added,
               mode: payload[:mode] || "eat"
             }
           }}

        {:error, :stale_reference} ->
          {:clarify, :stale_slot_reference}
      end
    end
  end

  defp availability_override(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         :ok <- require_source(payload.source),
         {:ok, week_plan} <- live_plan_by_start(payload.week_start),
         {:ok, slots} <- matching_slots(week_plan, payload, actor) do
      case skip_slots(slots) do
        {:ok, changed, already} ->
          {:ok,
           %Result{
             kind: :availability_overridden,
             data: %{
               week_plan_id: week_plan.id,
               week_start: week_plan.week_start_date,
               days: day_rows(week_plan, payload.days),
               meals: meal_labels(payload.slot_types),
               changed: changed,
               already: already
             }
           }}

        {:error, _reason} ->
          {:clarify, :availability_failed}
      end
    end
  end

  defp current_week_plan do
    case WeekPlans.get_week_plan_by_week_start(Week.start(Date.utc_today())) do
      %WeekPlans.WeekPlan{} = week_plan -> {:ok, week_plan}
      nil -> {:clarify, :week_plan_not_found}
    end
  end

  defp live_plan_by_start(%Date{} = week_start) do
    case WeekPlans.get_week_plan_by_week_start(week_start) do
      %WeekPlans.WeekPlan{} = week_plan -> {:ok, week_plan}
      nil -> {:clarify, :week_plan_not_found}
    end
  end

  defp live_plan_by_start(_week_start), do: {:clarify, :week_plan_not_found}

  # Only skipping is a chat-safe override: planned and leftover sources need a
  # recipe or producer that the text does not carry. Refusing is honest.
  defp require_source("skip"), do: :ok
  defp require_source(_source), do: {:clarify, :unsupported_availability_source}

  defp matching_slots(week_plan, payload, actor) do
    dates = MapSet.new(payload.days, &Week.date_for(week_plan.week_start_date, &1))
    types = MapSet.new(slot_types(payload.slot_types))

    slots =
      week_plan
      |> WeekPlans.list_slots()
      |> Enum.filter(fn slot ->
        slot.user_id == actor.id and MapSet.member?(dates, slot.date) and
          MapSet.member?(types, slot.slot_type)
      end)

    case slots do
      [] -> {:clarify, :no_matching_slots}
      slots -> {:ok, slots}
    end
  end

  defp skip_slots(slots) do
    slots
    |> Enum.reduce_while({:ok, 0, 0}, fn
      %Slot{source: :skip}, {:ok, changed, already} ->
        {:cont, {:ok, changed, already + 1}}

      slot, {:ok, changed, already} ->
        case WeekPlans.update_slot(slot, %{source: :skip}) do
          {:ok, _updated} -> {:cont, {:ok, changed + 1, already}}
          {:error, _reason} -> {:halt, {:error, :write_failed}}
        end
    end)
  end

  # Validated slot-type strings are mapped through the known vocabulary; never
  # through String.to_atom/1 on user input.
  defp slot_types(values) when is_list(values) do
    Enum.flat_map(values, fn value ->
      case Enum.find(Week.slot_types(), &(Atom.to_string(&1) == value)) do
        nil -> []
        slot_type -> [slot_type]
      end
    end)
  end

  defp day_rows(week_plan, days) do
    Enum.map(days, fn day ->
      %{
        date: Week.date_for(week_plan.week_start_date, day),
        label: Week.day_long_label(day)
      }
    end)
  end

  defp meal_labels(slot_types) do
    Enum.map(slot_types, fn
      "breakfast" -> "Breakfast"
      "lunch" -> "Lunch"
      "dinner" -> "Dinner"
      "snack" -> "Snacks"
      other -> other
    end)
  end

  # ---------------------------------------------------------------------------
  # profile.prefs_capture
  #
  # A capture only drafts a statement. Freezing it needs an explicit approval
  # from the surface, which calls `approve_preference/2`. The model may help
  # rewrite the wording, but it never writes.
  # ---------------------------------------------------------------------------

  defp profile_prefs_capture(%Action{payload: payload} = action, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, profile} <- Planning.ensure_profile(actor) do
      body = preference_body(payload.message, profile, actor, action.trace_id, ctx)

      {:ok,
       %Result{
         kind: :preference_draft,
         data: %{profile_id: profile.id, body: body},
         value: body
       }}
    end
  end

  defp preference_body(message, profile, actor, trace_id, ctx) do
    context = %{
      show_nutrition: actor.show_nutrition,
      input: message,
      profile: profile,
      trace_id: trace_id,
      history: Map.get(ctx, :history, []),
      taste_notes: RecipesApi.taste_notes_for_user(actor.id, show_nutrition: actor.show_nutrition)
    }

    case Llm.propose("profile.prefs_draft", context) do
      {:ok, %{payload: %{body: body}}} when is_binary(body) and body != "" ->
        PreferenceCapture.strip_goal_language(body)

      _unavailable ->
        Planning.draft_statement(profile)
    end
  end

  @doc """
  Freezes a chat-drafted preference statement for the actor's profile.

  Used by the draft card after the user presses *Approve statement*. The body
  comes from this process, never from the client, and the actor is re-read here.
  """
  def approve_preference(body, %User{} = actor) when is_binary(body) do
    with {:ok, actor} <- reauthorize(actor),
         {:ok, profile} <- Planning.ensure_profile(actor) do
      case Planning.approve_preference_statement(profile, actor, body) do
        {:ok, statement} -> {:ok, statement}
        {:error, _reason} -> {:error, :preference_not_saved}
      end
    end
  end

  def approve_preference(_body, _actor), do: {:error, :forbidden}

  # ---------------------------------------------------------------------------
  # profile.goals_set
  #
  # A goal is only useful when the profile can compute targets: all four manual
  # targets or body metrics plus a goal. A profile missing both clarifies and
  # points at the planning page instead of saving a goal block that cannot
  # resolve.
  # ---------------------------------------------------------------------------

  @goal_fields [
    :goal,
    :sex,
    :age,
    :height_cm,
    :weight_kg,
    :target_kcal,
    :target_protein_g,
    :target_carbs_g,
    :target_fat_g
  ]

  defp profile_goals_set(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, profile} <- Planning.ensure_profile(actor) do
      attrs =
        payload
        |> Map.take(@goal_fields)
        |> Map.put(:goals_opt_in, true)

      case Planning.update_profile(profile, attrs) do
        {:ok, updated} ->
          {:ok,
           %Result{
             kind: :profile_goals_set,
             data: %{goal: Atom.to_string(updated.goal)}
           }}

        {:error, %Ecto.Changeset{}} ->
          {:clarify, :goal_profile_incomplete}
      end
    end
  end

  # ---------------------------------------------------------------------------
  # shopping.add
  # ---------------------------------------------------------------------------

  defp shopping_add(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         :ok <- validate_plan_ref(payload[:week_plan_id]) do
      attrs = %{
        name: payload.name,
        category: payload[:category],
        quantity: payload[:quantity],
        unit: payload[:unit],
        week_plan_id: payload[:week_plan_id]
      }

      case ShoppingList.add_item(attrs, actor) do
        {:ok, item} ->
          {:ok, %Result{kind: :shopping_added, data: item_data(item, actor.show_nutrition)}}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset}

        {:error, :name_required} ->
          {:clarify, :item_name_required}

        {:error, :forbidden} ->
          {:error, :forbidden}

        {:error, _reason} ->
          {:clarify, :item_not_added}
      end
    end
  end

  # ---------------------------------------------------------------------------
  # shopping.check
  # ---------------------------------------------------------------------------

  defp shopping_check(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, item} <- resolve_item(payload) do
      if item.checked do
        # "Check off milk" on a bought row is already true. Never toggle it
        # back: that would silently undo the purchase.
        {:ok,
         %Result{
           kind: :shopping_checked,
           data: item_data(item, actor.show_nutrition, :already_checked)
         }}
      else
        check_item(item, actor)
      end
    end
  end

  defp check_item(item, actor) do
    case ShoppingList.toggle_item(item.id, actor, false) do
      {:ok, checked} ->
        {:ok,
         %Result{
           kind: :shopping_checked,
           data: item_data(checked, actor.show_nutrition, :checked)
         }}

      {:error, :stale} ->
        {:clarify, :item_changed}

      {:error, :forbidden} ->
        {:error, :forbidden}
    end
  end

  # ---------------------------------------------------------------------------
  # shopping.remove
  # ---------------------------------------------------------------------------

  defp shopping_remove(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, item} <- resolve_item(payload) do
      if item.source == :plan_generated do
        {:clarify, :plan_generated_item}
      else
        remove_item(item, actor)
      end
    end
  end

  defp remove_item(item, actor) do
    case ShoppingList.delete_item(item, actor) do
      {:ok, deleted} ->
        {:ok,
         %Result{
           kind: :shopping_removed,
           data: item_data(deleted, actor.show_nutrition)
         }}

      {:error, :forbidden} ->
        {:error, :forbidden}

      {:error, _reason} ->
        {:clarify, :item_not_removed}
    end
  end

  # ---------------------------------------------------------------------------
  # shopping.move_category
  # ---------------------------------------------------------------------------

  defp shopping_move_category(%Action{payload: payload}, ctx) do
    with {:ok, actor} <- authorize(ctx),
         {:ok, category} <- live_category(payload.category),
         {:ok, item} <- resolve_item(payload) do
      if item.source == :plan_generated do
        {:clarify, :plan_generated_item}
      else
        move_item(item, category, actor)
      end
    end
  end

  defp move_item(item, category, actor) do
    case ShoppingList.update_item(item, %{category: category}, actor) do
      {:ok, updated} ->
        {:ok,
         %Result{
           kind: :shopping_moved,
           data: item_data(updated, actor.show_nutrition)
         }}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset}

      {:error, :forbidden} ->
        {:error, :forbidden}

      {:error, _reason} ->
        {:clarify, :item_not_moved}
    end
  end

  # ---------------------------------------------------------------------------
  # Shared reads and helpers
  # ---------------------------------------------------------------------------

  defp authorize(ctx) do
    case Map.get(ctx, :actor) do
      %User{} = actor -> reauthorize(actor)
      _other -> {:error, :forbidden}
    end
  end

  defp reauthorize(%User{id: id}) do
    case Accounts.get_user(id) do
      %User{} = user -> {:ok, user}
      nil -> {:error, :forbidden}
    end
  end

  defp live_plan(id) when is_integer(id) do
    case WeekPlans.get_week_plan(id) do
      %WeekPlans.WeekPlan{} = week_plan -> {:ok, week_plan}
      nil -> {:clarify, :week_plan_not_found}
    end
  end

  defp live_plan(_id), do: {:clarify, :week_plan_not_found}

  defp live_slot(id) when is_integer(id) do
    case WeekPlans.get_slot(id) do
      %Slot{} = slot -> {:ok, slot}
      nil -> {:error, :not_found}
    end
  end

  defp live_slot(_id), do: {:error, :not_found}

  defp resolve_item(%{item_id: id}) when is_integer(id) do
    case ShoppingList.get_item(id) do
      %Item{} = item -> {:ok, item}
      nil -> {:clarify, :item_not_found}
    end
  end

  defp resolve_item(%{name: name}) when is_binary(name) do
    key = name_key(name)

    case Enum.filter(ShoppingList.list_items(), &(name_key(&1.name) == key)) do
      [] -> {:clarify, :item_not_found}
      [item] -> {:ok, item}
      # Two rows with the same name are a real choice (different units or
      # categories). Deleting or checking an arbitrary one would be wrong.
      matches -> {:clarify, {:ambiguous_item, length(matches)}}
    end
  end

  defp resolve_item(_payload), do: {:clarify, :item_not_found}

  defp name_key(name) do
    name
    |> String.downcase()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp validate_plan_ref(nil), do: :ok

  defp validate_plan_ref(id) when is_integer(id) do
    case WeekPlans.get_week_plan(id) do
      %WeekPlans.WeekPlan{} -> :ok
      nil -> {:clarify, :week_plan_not_found}
    end
  end

  defp validate_plan_ref(_id), do: {:clarify, :week_plan_not_found}

  defp live_category(category) when is_binary(category) do
    wanted = category |> String.trim() |> String.downcase()

    Enum.find(Item.categories(), &(to_string(&1) == wanted))
    |> case do
      nil -> {:clarify, :unknown_category}
      value -> {:ok, value}
    end
  end

  defp live_category(_category), do: {:clarify, :unknown_category}

  defp sync_shopping(week_plan) do
    case ShoppingList.sync_for_plan(week_plan) do
      {:ok, stats} -> Map.put(stats, :status, :ok)
      {:error, _reason} -> %{status: :failed}
    end
  end

  defp block_count(week_plan), do: length(Planner.approval_blockers(week_plan))

  defp item_data(%Item{} = item, show_nutrition, status \\ nil) do
    data = %{
      id: item.id,
      name: safe_name(item.name, show_nutrition),
      quantity: item.quantity,
      unit: safe_name(item.unit, show_nutrition),
      category: item.category,
      checked: item.checked
    }

    if status, do: Map.put(data, :status, status), else: data
  end

  # A confirmation card echoes a user- or proposal-supplied name. Neutralise
  # nutrition language for a hidden viewer before it can leave the handler,
  # exactly as Waste.safe_name does. Opted-in viewers see the name unchanged.
  defp safe_name(name, show_nutrition) when is_binary(name) do
    case Nutrition.filter(name, show_nutrition: show_nutrition == true) do
      {:ok, filtered} -> filtered
      {:blocked, _reason} -> "item"
    end
  end

  defp safe_name(nil, _show_nutrition), do: nil
  defp safe_name(_name, _show_nutrition), do: "item"

  defp resolution_action(resolution), do: field(resolution, :action)

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false
end
