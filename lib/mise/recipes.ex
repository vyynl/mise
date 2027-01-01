defmodule Mise.Recipes do
  @moduledoc """
  Recipe catalog, composition graph, import commits, and public JSON-LD.

  This context is the only writer of `recipes`, `recipe_ingredients` and
  `recipe_links`. Ingredient rows are created through
  `Mise.Ingredients.InternalApi`, never written here.

  Imports are proposals until `commit_import/3` or `commit_import_many/3` is
  called after user confirmation. Multi-import commits every selected proposal
  in one transaction. Decomposition creates child recipes linked `component_of`;
  pairings are links, never ingredient rows, so they stay out of core
  ingredients and public `recipeIngredient`.
  """

  import Ecto.Query

  alias Mise.Accounts
  alias Mise.Ingredients.InternalApi, as: IngredientsApi
  alias Mise.Nutrition

  alias Mise.Recipes.{
    IngredientParser,
    JsonLd,
    Recipe,
    RecipeIngredient,
    RecipeLink,
    RecipeRating,
    Slug,
    Tagging,
    TagWorker
  }

  alias Mise.{Repo, Text}

  # ---------------------------------------------------------------------------
  # Reads
  # ---------------------------------------------------------------------------

  def list_recipes(opts \\ []) do
    Recipe
    |> filter_query(opts[:query])
    |> filter_role(opts[:role])
    |> filter_meal_tag(opts[:meal_tag])
    |> filter_cuisine(opts[:cuisine])
    |> filter_public(opts[:public])
    |> order_by([r], desc: r.inserted_at)
    |> Repo.all()
  end

  @doc """
  Searches recipe titles, cuisines, and raw ingredient text.

  Terms are ANDed, so every term must appear in at least one of those fields.
  Results are newest first and capped by `:limit` (default 5).
  """
  def search_recipes(term, opts \\ []) when is_binary(term) do
    limit = Keyword.get(opts, :limit, 5)

    terms =
      term
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}\s-]/u, " ")
      |> String.split()
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    if terms == [] do
      []
    else
      query =
        from r in Recipe,
          left_join: i in assoc(r, :recipe_ingredients),
          distinct: true,
          order_by: [desc: r.inserted_at],
          limit: ^limit

      Enum.reduce(terms, query, fn term, query ->
        where(
          query,
          [r, i],
          fragment("instr(lower(?), ?) > 0", r.title, ^term) or
            fragment("instr(lower(?), ?) > 0", r.cuisine, ^term) or
            fragment("instr(lower(?), ?) > 0", i.raw_text, ^term)
        )
      end)
      |> Repo.all()
    end
  end

  def list_public_recipes(opts \\ []) do
    list_recipes(Keyword.put(opts, :public, true))
  end

  def list_cuisines do
    Repo.all(
      from r in Recipe,
        where: not is_nil(r.cuisine) and r.cuisine != "",
        distinct: true,
        select: r.cuisine,
        order_by: [asc: r.cuisine]
    )
  end

  def get_recipe(id) when is_integer(id), do: Repo.get(Recipe, id)
  def get_recipe(_), do: nil

  def get_recipe_by_slug(slug) when is_binary(slug), do: Repo.get_by(Recipe, slug: slug)
  def get_recipe_by_slug(_), do: nil

  @doc """
  Recipes by id as a `%{id => recipe}` map.

  Used by the week-plan grid (and later the planner) to render titles without
  an N+1 query. Unknown ids are simply absent.
  """
  def list_recipes_by_ids(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> case do
      [] ->
        %{}

      ids ->
        Recipe
        |> where([r], r.id in ^ids)
        |> Repo.all()
        |> Map.new(fn recipe -> {recipe.id, recipe} end)
    end
  end

  @doc "Loads a recipe with the associations needed by detail/public pages."
  def get_recipe_by_slug!(slug) do
    Recipe
    |> Repo.get_by!(slug: slug)
    |> preload_recipe()
  end

  def preload_recipe(%Recipe{} = recipe) do
    Repo.preload(recipe, [:recipe_ingredients, :parent_recipe])
  end

  @doc "Core ingredient lines (pairings are links, so they are absent here)."
  def core_ingredients(%Recipe{id: id}) do
    Repo.all(
      from ri in RecipeIngredient,
        where: ri.recipe_id == ^id,
        order_by: [asc: ri.display_order],
        preload: [:ingredient]
    )
  end

  @doc """
  Ingredient lines for a recipe plus its `component_of` children, scaled
  relative to one batch of the parent. Each entry is `%{line: line, factor:
  Decimal}` so callers multiply their own batch scale by `factor`.

  Components are not double counted: a component already selected elsewhere in
  the same meal can be passed in `:exclude_component_ids`, recursive cycles are
  ignored, and parent placeholder lines naming a component are skipped.
  """
  def expanded_ingredients(%Recipe{} = recipe, opts \\ []) do
    exclude = MapSet.new(Keyword.get(opts, :exclude_component_ids, []))
    expand_recipe(recipe, Decimal.new(1), MapSet.new([recipe.id]), exclude)
  end

  defp expand_recipe(recipe, factor, visited, exclude) do
    children =
      recipe
      |> components()
      |> Enum.map(& &1.recipe)
      |> Enum.reject(fn child ->
        MapSet.member?(exclude, child.id) or MapSet.member?(visited, child.id)
      end)

    component_titles =
      children
      |> Enum.map(&String.downcase(&1.title || ""))
      |> Enum.reject(&(&1 == ""))

    own =
      recipe
      |> core_ingredients()
      |> Enum.reject(fn line -> component_placeholder?(line, component_titles) end)
      |> Enum.map(fn line -> %{line: line, factor: factor} end)

    nested =
      Enum.flat_map(children, fn child ->
        child_factor =
          Decimal.mult(
            factor,
            Decimal.div(
              Decimal.new(recipe.servings || 1),
              Decimal.new(max(child.servings || 1, 1))
            )
          )

        expand_recipe(child, child_factor, MapSet.put(visited, child.id), exclude)
      end)

    own ++ nested
  end

  defp component_placeholder?(line, titles) do
    raw = String.downcase(to_string(line.raw_text || ""))
    titles != [] and Enum.any?(titles, fn title -> String.contains?(raw, title) end)
  end

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  def create_recipe(attrs, %Mise.Accounts.User{} = user) do
    attrs = populate_manual_tags_on_create(attrs)

    result =
      Repo.transaction(fn ->
        case do_create_recipe(attrs, user) do
          {:ok, recipe} -> recipe
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, recipe} ->
        enqueue_tag_worker([recipe])
        {:ok, recipe}

      other ->
        other
    end
  end

  def update_recipe(%Recipe{} = recipe, attrs) do
    attrs = lock_changed_tags(recipe, attrs)
    {raw_ingredients, attrs} = Map.pop(attrs, :raw_ingredients)
    {structured, attrs} = Map.pop(attrs, :ingredients)

    attrs =
      if is_nil(raw_ingredients) do
        attrs
      else
        Map.put(attrs, :raw_ingredients, normalize_raw_ingredients(raw_ingredients))
      end

    Repo.transaction(fn ->
      with {:ok, updated} <-
             recipe |> Recipe.changeset(attrs) |> Repo.update(),
           {:ok, updated} <-
             maybe_replace_ingredients(updated, raw_ingredients, structured) do
        updated
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Marks every recipe in `ids` public.

  Used when a cookbook is published so public cookbooks can show their member
  recipes in public listings without per-recipe visibility banners. This is a
  one-way cascade; unpublishing a cookbook leaves recipes public.
  """
  def publish_recipes(ids) when is_list(ids) do
    ids = ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids != [] do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.update_all(
        from(r in Recipe, where: r.id in ^ids),
        set: [public: true, updated_at: now]
      )
    end

    :ok
  end

  def publish_recipes(_ids), do: :ok

  def delete_recipe(%Recipe{} = recipe) do
    Repo.transaction(fn ->
      Repo.delete_all(
        from l in RecipeLink,
          where:
            l.from_recipe_id == ^recipe.id or
              (l.to_type == :recipe and l.to_id == ^recipe.id)
      )

      Repo.delete_all(from r in RecipeRating, where: r.recipe_id == ^recipe.id)
      Repo.delete!(recipe)
    end)
  end

  # ---------------------------------------------------------------------------
  # Ratings and comments
  # ---------------------------------------------------------------------------

  @doc "All household ratings for a recipe, newest first."
  def list_ratings(recipe_id) when is_integer(recipe_id) do
    Repo.all(
      from r in RecipeRating,
        where: r.recipe_id == ^recipe_id,
        order_by: [desc: r.rating_date, desc: r.id]
    )
  end

  def list_ratings(_recipe_id), do: []

  @doc "One member's rating for a recipe, if it exists."
  def get_recipe_rating(recipe_id, user_id)
      when is_integer(recipe_id) and is_integer(user_id) do
    Repo.get_by(RecipeRating, recipe_id: recipe_id, user_id: user_id)
  end

  def get_recipe_rating(_recipe_id, _user_id), do: nil

  @doc """
  Creates or updates a member's half-star rating and optional comment.

  `eaten_on` (or `rating_date`) selects the day the recipe was eaten and
  defaults to today when omitted. Future dates and ratings outside 0.5-5.0 in
  half-star steps are rejected by the changeset.
  """
  def rate_recipe(%Recipe{id: recipe_id}, %Mise.Accounts.User{id: user_id}, attrs)
      when is_map(attrs) do
    rating_attrs =
      %{
        recipe_id: recipe_id,
        user_id: user_id,
        rating: attr(attrs, :rating),
        comment: attr(attrs, :comment),
        rating_date: eaten_on(attrs)
      }

    recipe_id
    |> get_recipe_rating(user_id)
    |> Kernel.||(%RecipeRating{})
    |> RecipeRating.changeset(rating_attrs)
    |> Repo.insert_or_update()
  end

  defp eaten_on(attrs) do
    case attr(attrs, :eaten_on) || attr(attrs, :rating_date) do
      nil ->
        Date.utc_today()

      "" ->
        Date.utc_today()

      %Date{} = date ->
        date

      value when is_binary(value) ->
        case Date.from_iso8601(String.trim(value)) do
          {:ok, date} -> date
          {:error, _reason} -> value
        end

      value ->
        value
    end
  end

  @doc """
  Deletes a rating from a recipe.

  Only the recipe's owner (`created_by`) or an administrator may remove a
  rating. Returns `{:ok, deleted}` or an error.
  """
  def delete_rating(rating_id, %Mise.Accounts.User{} = user) when is_integer(rating_id) do
    with %RecipeRating{} = rating <- Repo.get(RecipeRating, rating_id),
         %Recipe{} = recipe <- get_recipe(rating.recipe_id),
         :ok <- authorize_rating_deletion(recipe, user) do
      Repo.delete(rating)
    else
      nil -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  def delete_rating(_rating_id, _user), do: {:error, :forbidden}

  defp authorize_rating_deletion(%Recipe{created_by: user_id}, %Mise.Accounts.User{id: user_id}),
    do: :ok

  defp authorize_rating_deletion(%Recipe{}, %Mise.Accounts.User{} = user) do
    if Accounts.admin?(user), do: :ok, else: {:error, :forbidden}
  end

  @doc """
  Aggregate rating signals for a set of recipes.

  Returns `%{recipe_id => %{average, count, comment_count, praise_count,
  comments}}`. Comments are nutrition-filtered with the viewer's flag; set
  `include_comments: false` for planner scoring that only needs the numbers.
  """
  def rating_summaries(recipe_ids, opts \\ []) when is_list(recipe_ids) do
    ids =
      recipe_ids
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()

    if ids == [] do
      %{}
    else
      include_comments = Keyword.get(opts, :include_comments, true)
      show_nutrition = Keyword.get(opts, :show_nutrition, false)

      Repo.all(
        from r in RecipeRating,
          where: r.recipe_id in ^ids,
          order_by: [desc: r.rating_date, desc: r.id]
      )
      |> Enum.group_by(& &1.recipe_id)
      |> Map.new(fn {recipe_id, rows} ->
        {recipe_id, summarize_ratings(rows, include_comments, show_nutrition)}
      end)
    end
  end

  @doc "Aggregate rating signals for one recipe."
  def rating_summary(recipe_id, opts \\ [])

  def rating_summary(recipe_id, opts) when is_integer(recipe_id) do
    recipe_id
    |> then(&rating_summaries([&1], opts))
    |> Map.get(recipe_id, empty_rating_summary())
  end

  def rating_summary(_recipe_id, _opts), do: empty_rating_summary()

  @doc """
  A member's own rating comments, ready for chat/planner taste context.

  Each entry includes the recipe title, half-star rating, filtered comment and
  rating date. Comments pass through `Nutrition.filter/2` with the viewer's
  flag so hidden-nutrition users never leak nutrition prose into a prompt.
  """
  def taste_notes_for_user(user_id, opts \\ [])

  def taste_notes_for_user(user_id, opts) when is_integer(user_id) do
    show_nutrition = Keyword.get(opts, :show_nutrition, false)
    limit = Keyword.get(opts, :limit, 12)

    Repo.all(
      from r in RecipeRating,
        join: recipe in Recipe,
        on: recipe.id == r.recipe_id,
        where: r.user_id == ^user_id,
        order_by: [desc: r.rating_date, desc: r.id],
        limit: ^limit,
        select: {r, recipe.id, recipe.title}
    )
    |> Enum.map(fn {rating, recipe_id, title} ->
      %{
        recipe_id: recipe_id,
        recipe_title: safe_taste_text(title, show_nutrition) || "Recipe",
        rating: Decimal.to_float(rating.rating),
        comment: safe_taste_text(rating.comment, show_nutrition),
        rating_date: rating.rating_date
      }
    end)
  end

  def taste_notes_for_user(_user_id, _opts), do: []

  defp summarize_ratings(rows, include_comments, show_nutrition) do
    count = length(rows)
    total = Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.rating, &2))

    average =
      total
      |> Decimal.div(Decimal.new(count))
      |> Decimal.round(2)
      |> Decimal.to_float()

    comment_rows = Enum.filter(rows, &present_comment?/1)

    praise_count =
      Enum.count(comment_rows, &(Decimal.compare(&1.rating, Decimal.new(4)) != :lt))

    comments =
      if include_comments do
        comment_rows
        |> Enum.map(fn row ->
          %{
            user_id: row.user_id,
            rating: Decimal.to_float(row.rating),
            comment: safe_taste_text(row.comment, show_nutrition),
            rating_date: row.rating_date
          }
        end)
        |> Enum.reject(&is_nil(&1.comment))
        |> Enum.take(5)
      else
        []
      end

    %{
      average: average,
      count: count,
      comment_count: length(comment_rows),
      praise_count: praise_count,
      comments: comments
    }
  end

  defp empty_rating_summary do
    %{average: nil, count: 0, comment_count: 0, praise_count: 0, comments: []}
  end

  defp present_comment?(%RecipeRating{comment: comment}) do
    is_binary(comment) and String.trim(comment) != ""
  end

  defp safe_taste_text(text, show_nutrition) when is_binary(text) do
    text
    |> String.trim()
    |> filter_taste_text(show_nutrition)
  end

  defp safe_taste_text(_text, _show_nutrition), do: nil

  defp filter_taste_text("", _show_nutrition), do: nil

  defp filter_taste_text(trimmed, show_nutrition) do
    case Nutrition.filter(trimmed, show_nutrition: show_nutrition) do
      {:ok, filtered} -> present_text(filtered)
      _blocked -> nil
    end
  end

  defp present_text(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present_text(_text), do: nil

  defp attr(attrs, key) when is_atom(key),
    do: Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))

  def add_link(%Recipe{} = recipe, attrs) do
    attrs = Map.merge(%{from_recipe_id: recipe.id}, Map.new(attrs))

    if attrs[:to_type] == :recipe and attrs[:to_id] == recipe.id do
      {:error, :self_link}
    else
      %RecipeLink{}
      |> RecipeLink.changeset(attrs)
      |> Repo.insert()
    end
  end

  @doc """
  Splits a recipe into component recipes.

  Each component is created as a normal recipe, linked `component_of` the
  parent, and inserted in one transaction. A component inherits the parent's
  serving count unless it supplies one. Returns `{:ok, components}` or an error
  that rolls the whole split back.
  """
  def split_recipe(_parent, [], _user), do: {:error, :no_components}

  def split_recipe(%Recipe{} = parent, components, %Mise.Accounts.User{} = user)
      when is_list(components) do
    Repo.transaction(fn ->
      Enum.map(components, &split_component(parent, &1, user))
    end)
  end

  defp split_component(parent, attrs, user) do
    attrs =
      %{role: :component, servings: parent.servings, parent_recipe_id: parent.id}
      |> Map.merge(Map.new(attrs))

    with {:ok, child} <- do_create_recipe(attrs, user),
         {:ok, _link} <-
           add_link(child, %{to_type: :recipe, to_id: parent.id, link_type: :component_of}) do
      child
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  def delete_link(%Recipe{id: recipe_id}, link_id) do
    Repo.delete_all(
      from l in RecipeLink,
        where: l.id == ^link_id and l.from_recipe_id == ^recipe_id
    )
  end

  @doc """
  Reassigns a merged ingredient's recipe lines and ingredient links to the
  target. Called by `Mise.Ingredients.Merge` inside its catalog transaction.
  """
  def reassign_ingredient(from_id, to_id) do
    Repo.update_all(
      from(ri in RecipeIngredient, where: ri.ingredient_id == ^from_id),
      set: [ingredient_id: to_id]
    )

    reassign_ingredient_links(from_id, to_id)
    :ok
  end

  @doc "Deletes recommendation links that point at a removed ingredient."
  def forget_ingredient(ingredient_id) do
    Repo.delete_all(
      from l in RecipeLink,
        where: l.to_type == :ingredient and l.to_id == ^ingredient_id
    )

    :ok
  end

  defp reassign_ingredient_links(from_id, to_id) do
    from_id
    |> ingredient_links()
    |> Enum.each(fn link ->
      if target_link_exists?(link, to_id) do
        Repo.delete!(link)
      else
        link
        |> Ecto.Changeset.change(to_id: to_id)
        |> Repo.update!()
      end
    end)
  end

  defp ingredient_links(ingredient_id) do
    Repo.all(
      from l in RecipeLink,
        where: l.to_type == :ingredient and l.to_id == ^ingredient_id
    )
  end

  defp target_link_exists?(link, to_id) do
    Repo.exists?(
      from l in RecipeLink,
        where:
          l.from_recipe_id == ^link.from_recipe_id and l.to_type == :ingredient and
            l.to_id == ^to_id and l.link_type == ^link.link_type
    )
  end

  # ---------------------------------------------------------------------------
  # Composition graph
  # ---------------------------------------------------------------------------

  @doc "Recommendation links out of this recipe (pairing / served_with / substitute)."
  def recommendations(%Recipe{id: id}) do
    links =
      Repo.all(
        from l in RecipeLink,
          where:
            l.from_recipe_id == ^id and
              l.link_type in ^RecipeLink.recommendation_types(),
          order_by: [asc: l.display_order]
      )

    recipe_ids = for %RecipeLink{to_type: :recipe, to_id: rid} <- links, do: rid

    ingredient_ids =
      for %RecipeLink{to_type: :ingredient, to_id: iid} <- links, do: iid

    recipes = list_recipes_by_ids(recipe_ids)
    ingredients = IngredientsApi.get_ingredients(ingredient_ids)

    links
    |> Enum.map(fn link ->
      target =
        case link.to_type do
          :recipe -> Map.get(recipes, link.to_id)
          :ingredient -> Map.get(ingredients, link.to_id)
          _other -> nil
        end

      %{link: link, target: target}
    end)
    |> Enum.reject(&is_nil(&1.target))
  end

  @doc "Pairing and served_with recommendations that can accompany this recipe."
  def suggested_companions(%Recipe{} = recipe) do
    recipe
    |> recommendations()
    |> Enum.filter(fn
      %{link: %{link_type: link_type}} when link_type in [:pairing, :served_with] -> true
      _ -> false
    end)
  end

  @doc "Substitute links; these are swaps, never add-on dishes."
  def substitutes(%Recipe{} = recipe) do
    recipe
    |> recommendations()
    |> Enum.filter(fn %{link: %{link_type: :substitute}} -> true end)
  end

  @doc "Component recipes that are genuine parts of this recipe."
  def components(%Recipe{id: id}) do
    links =
      Repo.all(
        from l in RecipeLink,
          where:
            l.to_type == :recipe and l.to_id == ^id and
              l.link_type == :component_of,
          order_by: [asc: l.display_order]
      )

    recipes = list_recipes_by_ids(Enum.map(links, & &1.from_recipe_id))

    links
    |> Enum.map(&%{link: &1, recipe: Map.get(recipes, &1.from_recipe_id)})
    |> Enum.reject(&is_nil(&1.recipe))
  end

  def component_titles(%Recipe{} = recipe) do
    recipe |> components() |> Enum.map(& &1.recipe.title)
  end

  @doc "The composite this recipe belongs to, if any."
  def parent(%Recipe{parent_recipe_id: nil}), do: nil
  def parent(%Recipe{parent_recipe_id: id}), do: get_recipe(id)

  @doc "Builds the public JSON-LD map for a recipe."
  def json_ld(%Recipe{} = recipe, base_url) do
    JsonLd.for_recipe(recipe, base_url, component_titles(recipe))
  end

  # ---------------------------------------------------------------------------
  # Import commit
  # ---------------------------------------------------------------------------

  @doc """
  Commits a reviewed import proposal. `opts[:components]` defaults to the
  proposal's proposed split; pass `[]` to reject the split.
  """
  def commit_import(%{} = proposal, %Mise.Accounts.User{} = user, opts \\ []) do
    result =
      Repo.transaction(fn ->
        case do_commit_import(proposal, user, opts) do
          {:ok, recipe} -> recipe
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, recipe} ->
        enqueue_prefill_for([recipe])
        enqueue_tag_worker([recipe])
        {:ok, recipe}

      other ->
        other
    end
  end

  @doc """
  Commits several reviewed proposals in one transaction.

  Either every selected recipe is created or none are. Each proposal is still
  validated through the same recipe changeset and ingredient pipeline as
  `commit_import/3`, and separate proposals stay separate recipes.
  """
  def commit_import_many(proposals, user, opts \\ [])

  def commit_import_many([], _user, _opts), do: {:error, :no_proposals}

  def commit_import_many(proposals, %Mise.Accounts.User{} = user, opts)
      when is_list(proposals) do
    result = Repo.transaction(fn -> insert_proposals(proposals, user, opts, []) end)

    case result do
      {:ok, recipes} ->
        enqueue_prefill_for(recipes)
        enqueue_tag_worker(recipes)
        {:ok, recipes}

      other ->
        other
    end
  end

  defp insert_proposals([], _user, _opts, recipes), do: Enum.reverse(recipes)

  defp insert_proposals([proposal | rest], user, opts, recipes) do
    case do_commit_import(proposal, user, opts) do
      {:ok, recipe} -> insert_proposals(rest, user, opts, [recipe | recipes])
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp enqueue_prefill_for(recipes) do
    ids =
      recipes
      |> Enum.filter(&match?(%Recipe{}, &1))
      |> Enum.flat_map(fn recipe ->
        Repo.all(
          from ri in RecipeIngredient,
            where: ri.recipe_id == ^recipe.id and not is_nil(ri.ingredient_id),
            select: ri.ingredient_id
        )
      end)
      |> Enum.uniq()

    IngredientsApi.enqueue_usda_prefill(ids)
  end

  defp enqueue_tag_worker(recipes) do
    jobs =
      recipes
      |> Enum.filter(&match?(%Recipe{}, &1))
      |> Enum.map(&TagWorker.new(%{"recipe_id" => &1.id}))

    case jobs do
      [] ->
        :ok

      jobs ->
        _ = Oban.insert_all(jobs)
        :ok
    end
  end

  defp do_commit_import(%{} = proposal, %Mise.Accounts.User{} = user, opts) do
    components = Keyword.get(opts, :components, Map.get(proposal, :components, []))
    public = Keyword.get(opts, :public, false)

    meal_tags =
      Map.take(proposal, [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks])

    attrs =
      %{
        title: proposal[:title],
        role: proposal[:role] || :entree,
        cuisine: proposal[:cuisine],
        main_protein: proposal[:main_protein],
        skill_level: proposal[:skill_level],
        manual_tags: proposal[:manual_tags] || [],
        chef_or_origin: proposal[:chef_or_origin],
        servings: proposal[:servings] || 2,
        prep_minutes: proposal[:prep_minutes],
        cook_minutes: proposal[:cook_minutes],
        active_minutes: proposal[:active_minutes],
        passive_minutes: proposal[:passive_minutes],
        passive_note: proposal[:passive_note],
        instructions: proposal[:instructions],
        image_url: proposal[:image_url],
        notes: proposal[:notes] || proposal[:description],
        source_url: proposal[:source_url],
        raw_ingredients: proposal[:raw_ingredients] || [],
        ingredients: proposal[:ingredients],
        public: public
      }
      |> Map.merge(meal_tags)

    with {:ok, recipe} <- do_create_recipe(attrs, user) do
      do_attach_components(recipe, components, user)
    end
  end

  @doc """
  Applies auto-generated tags without overwriting fields a human locked.

  `attrs` may be string or atom keyed. Returns `{:ok, recipe}`.
  """
  def apply_auto_tags(%Recipe{} = recipe, attrs) when is_map(attrs) do
    locked = MapSet.new(recipe.manual_tags || [])

    allowed = [
      "cuisine",
      "main_protein",
      "skill_level",
      "meal_breakfast",
      "meal_lunch",
      "meal_dinner",
      "meal_snacks"
    ]

    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Enum.reduce(%{}, fn {key, value}, acc ->
        if key in allowed and not MapSet.member?(locked, key) do
          Map.put(acc, String.to_existing_atom(key), value)
        else
          acc
        end
      end)

    if map_size(attrs) == 0 do
      {:ok, recipe}
    else
      recipe |> Recipe.changeset(attrs) |> Repo.update()
    end
  end

  @doc "Applies deterministic tags to a recipe struct or attrs map, never overwriting manual tags."
  def apply_deterministic_tags(%Recipe{} = recipe) do
    inferred =
      recipe
      |> Map.from_struct()
      |> Map.put(:raw_ingredients, recipe.raw_ingredients || [])
      |> Tagging.infer()

    has_meal_tags? =
      Enum.any?([:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks], &Map.get(recipe, &1))

    inferred =
      if has_meal_tags? do
        Map.drop(inferred, [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks])
      else
        inferred
      end

    inferred =
      Enum.reduce([:cuisine, :main_protein, :skill_level], inferred, fn field, acc ->
        if Map.get(recipe, field) in [nil, ""], do: acc, else: Map.delete(acc, field)
      end)

    apply_auto_tags(recipe, inferred)
  end

  @doc "Recipes still carrying the old lunch default that need a bulk review."
  def list_meal_tag_review do
    Repo.all(
      from r in Recipe,
        where:
          r.meal_tag_default_version < 2 and r.meal_lunch == true and
            r.role in [:entree, :side, :sauce],
        order_by: [asc: r.title, asc: r.id]
    )
  end

  @doc """
  Resolves the bulk meal-tag review for `ids` using `:keep` (keep lunch) or
  `:remove_lunch` (remove lunch), marking the new default version so rows leave
  the review list.
  """
  def resolve_meal_tag_review(ids, action) when action in [:keep, :remove_lunch] do
    ids = ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      {:ok, 0}
    else
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      updates =
        if action == :remove_lunch,
          do: [meal_tag_default_version: 2, meal_lunch: false, updated_at: now],
          else: [meal_tag_default_version: 2, updated_at: now]

      {count, _} =
        Repo.update_all(from(r in Recipe, where: r.id in ^ids), set: updates)

      {:ok, count}
    end
  end

  @doc "Records that a recipe was cooked on `date` (defaults to today)."
  def mark_cooked(%Recipe{} = recipe), do: mark_cooked(recipe, Date.utc_today())

  def mark_cooked(%Recipe{id: id} = recipe, %Date{} = date) do
    with %Recipe{} <- get_recipe(id) do
      recipe
      |> Ecto.Changeset.change(last_cooked_on: date)
      |> Repo.update()
    end
  end

  def mark_cooked(_recipe, _date), do: {:error, :not_found}

  # ---------------------------------------------------------------------------
  # Weight model (planner input)
  # ---------------------------------------------------------------------------

  @doc "Portion weight: cooked override → raw × yield → `:unknown`."
  def portion_weight(%Recipe{} = recipe), do: Recipe.cooked_weight_per_serving(recipe)

  def slot_compatible?(%Recipe{} = recipe, slot_type),
    do: Recipe.slot_compatible?(recipe, slot_type)

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp populate_manual_tags_on_create(attrs) when is_map(attrs) do
    present =
      Recipe.tag_fields()
      |> Enum.filter(fn field ->
        Map.has_key?(attrs, field) or Map.has_key?(attrs, Atom.to_string(field))
      end)

    existing =
      case Map.get(attrs, :manual_tags) || Map.get(attrs, "manual_tags") do
        list when is_list(list) -> Enum.map(list, &to_string/1)
        _ -> []
      end

    Map.put(attrs, :manual_tags, Enum.uniq(existing ++ present))
  end

  defp lock_changed_tags(%Recipe{} = recipe, attrs) when is_map(attrs) do
    changed =
      Recipe.tag_fields()
      |> Enum.filter(fn field ->
        key = if Map.has_key?(attrs, field), do: field, else: Atom.to_string(field)

        Map.has_key?(attrs, key) and
          not same_tag_value?(Map.get(recipe, field), Map.get(attrs, key))
      end)

    existing = recipe.manual_tags || []
    provided = Map.get(attrs, :manual_tags) || Map.get(attrs, "manual_tags")
    provided = if is_list(provided), do: Enum.map(provided, &to_string/1), else: []

    Map.put(attrs, :manual_tags, Enum.uniq(existing ++ changed ++ provided))
  end

  defp same_tag_value?(left, right) when is_boolean(left) or left == nil do
    normalize_bool(left) == normalize_bool(right)
  end

  defp same_tag_value?(left, right), do: to_string(left) == to_string(right)

  defp normalize_bool(true), do: true
  defp normalize_bool("true"), do: true
  defp normalize_bool(1), do: true
  defp normalize_bool("1"), do: true
  defp normalize_bool(_), do: false

  defp do_create_recipe(attrs, user) do
    {structured, attrs} = Map.pop(attrs, :ingredients)

    raw_ingredients =
      case {normalize_raw_ingredients(Map.get(attrs, :raw_ingredients)), structured} do
        {[], rows} when is_list(rows) and rows != [] -> Enum.map(rows, &row_raw_text/1)
        {raw, _rows} -> raw
      end

    attrs =
      attrs
      |> Map.put(:raw_ingredients, raw_ingredients)
      |> Map.put(:created_by, user.id)

    with {:ok, recipe} <- insert_with_unique_slug(attrs),
         {:ok, recipe} <- apply_deterministic_tags(recipe) do
      replace_ingredients(recipe, raw_ingredients, structured)
    end
  end

  defp insert_with_unique_slug(attrs, attempt \\ 0) do
    slug = attrs[:slug] || attrs[:title] || "recipe"
    attrs = Map.put(attrs, :slug, unique_slug(slug))

    case %Recipe{} |> Recipe.changeset(attrs) |> Repo.insert() do
      {:error, %Ecto.Changeset{errors: errors} = changeset} when attempt < 3 ->
        if Keyword.has_key?(errors, :slug) do
          insert_with_unique_slug(attrs, attempt + 1)
        else
          {:error, changeset}
        end

      result ->
        result
    end
  end

  defp unique_slug(value) do
    base = Slug.slugify(to_string(value))

    if Repo.exists?(from r in Recipe, where: r.slug == ^base) do
      unique_slug(Slug.with_suffix(base))
    else
      base
    end
  end

  defp maybe_replace_ingredients(recipe, nil, nil), do: {:ok, recipe}

  defp maybe_replace_ingredients(recipe, raw_ingredients, structured) do
    replace_ingredients(recipe, normalize_raw_ingredients(raw_ingredients), structured)
  end

  defp normalize_raw_ingredients(nil), do: []

  defp normalize_raw_ingredients(text) when is_binary(text) do
    text
    |> Text.decode_entities()
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_raw_ingredients(list) when is_list(list) do
    list
    |> Enum.map(&to_string/1)
    |> Enum.map(&Text.decode_entities/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp replace_ingredients(recipe, raw_ingredients, structured) do
    Repo.delete_all(from ri in RecipeIngredient, where: ri.recipe_id == ^recipe.id)

    catalog = Mise.Ingredients.list_ingredients()
    conversions = IngredientsApi.conversions_for(Enum.map(catalog, & &1.id))

    recipe
    |> insert_rows(ingredient_rows(raw_ingredients, structured), catalog, conversions)
  end

  defp ingredient_rows(raw_ingredients, structured) do
    rows =
      case structured do
        list when is_list(list) and list != [] -> list
        _ -> Enum.map(raw_ingredients, &%{raw: &1})
      end

    rows
    |> Enum.reject(&(row_raw_text(&1) == "" and blank?(Map.get(&1, :name))))
    |> Enum.with_index()
  end

  defp insert_rows(recipe, rows, catalog, conversions) do
    rows
    |> Enum.reduce_while({:ok, recipe, nil}, fn {row, index}, {:ok, recipe, group} ->
      step_row(recipe, row, index, group, catalog, conversions)
    end)
    |> case do
      {:ok, recipe, _group} -> {:ok, recipe}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp step_row(recipe, row, index, group, catalog, conversions) do
    parsed = row_to_parsed(row)

    if parsed.group? do
      {:cont, {:ok, recipe, parsed.group_name}}
    else
      insert_row(recipe, parsed, parsed.group_name || group, index, catalog, conversions)
    end
  end

  defp insert_row(recipe, parsed, group, index, catalog, conversions) do
    case insert_ingredient_line(recipe, parsed, group, index, catalog, conversions) do
      {:ok, _line} -> {:cont, {:ok, recipe, group}}
      {:error, changeset} -> {:halt, {:error, changeset}}
    end
  end

  defp row_to_parsed(row) do
    parsed =
      if Map.has_key?(row, :name) or Map.has_key?(row, "name") do
        normalize_row(row)
      else
        IngredientParser.parse(row_raw_text(row))
      end

    %{
      raw: parsed.raw,
      name: parsed.name,
      notes: parsed.notes,
      group_name: parsed.group_name,
      group?: parsed.group?,
      quantity: parsed.quantity,
      unit: parsed.unit,
      amount_dimension: parsed.amount_dimension,
      measurement_components: parsed.measurement_components,
      measurement_kind: parsed.measurement_kind,
      grams: parsed.grams,
      conversion_source: parsed.conversion_source,
      match: Map.get(parsed, :match),
      create_new: Map.get(parsed, :create_new, false)
    }
  end

  defp normalize_row(row) do
    row = Map.new(row, fn {key, value} -> {normalize_key(key), value} end)
    raw = row_raw_text(row)

    %{
      raw: Text.decode_entities(raw || ""),
      name: to_string(row[:name] || "") |> Text.decode_entities(),
      notes: text_or_nil(row[:notes]) |> Text.decode_optional(),
      group_name: text_or_nil(row[:group_name] || row[:group]),
      group?: false,
      quantity: decimal_or_nil(row[:quantity]),
      unit: text_or_nil(row[:unit]),
      amount_dimension: atom_or_nil(row[:amount_dimension]),
      measurement_components: row[:measurement_components] || [],
      measurement_kind: atom_or_nil(row[:measurement_kind]),
      grams: decimal_or_nil(row[:grams]),
      conversion_source: atom_or_nil(row[:conversion_source]),
      match: row[:match],
      create_new: truthy?(row[:create_new])
    }
  end

  defp insert_ingredient_line(recipe, parsed, group, index, catalog, conversions) do
    resolved = resolve_ingredient(parsed, catalog)
    ingredient = resolved.ingredient

    {grams, conversion_source} =
      conversion(ingredient, parsed, conversions)

    attrs = %{
      ingredient_id: ingredient && ingredient.id,
      raw_text: parsed.raw,
      notes: parsed.notes,
      group_name: group,
      quantity: parsed.quantity,
      unit: parsed.unit,
      grams: grams,
      amount_dimension: parsed.amount_dimension,
      measurement_components: parsed.measurement_components,
      measurement_kind: parsed.measurement_kind || :unknown,
      usage: usage_for(parsed),
      conversion_source: conversion_source,
      match_confidence: resolved.confidence,
      match_reason: resolved.reason && to_string(resolved.reason),
      display_order: index
    }

    %RecipeIngredient{recipe_id: recipe.id}
    |> RecipeIngredient.changeset(attrs)
    |> Repo.insert()
  end

  defp usage_for(parsed) do
    text =
      [Map.get(parsed, :raw), Map.get(parsed, :name), Map.get(parsed, :notes)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> String.downcase()

    if String.contains?(text, "oil") and
         (String.contains?(text, "frying") or String.contains?(text, "deep fry") or
            String.contains?(text, "deep-fry")) do
      :frying_oil
    else
      :normal
    end
  end

  defp resolve_ingredient(%{name: name}, _catalog) when name in [nil, ""] do
    %{ingredient: nil, confidence: nil, reason: nil}
  end

  defp resolve_ingredient(parsed, catalog) do
    name = String.trim(parsed.name)
    defaults = IngredientsApi.import_defaults(name, parsed)

    resolved =
      cond do
        parsed.create_new ->
          stub(parsed, name, defaults, :created)

        ingredient = selected_ingredient(parsed) ->
          learn_alias(ingredient, name)
          matched(ingredient, parsed, nil, :selected)

        match = IngredientsApi.auto_match(name, ingredients: catalog) ->
          learn_alias(match.ingredient, name)
          %{ingredient: match.ingredient, confidence: match.score, reason: match.reason}

        true ->
          stub(parsed, name, defaults, :created)
      end

    enrich_import_defaults(resolved, defaults)
  end

  defp stub(_parsed, name, defaults, reason) do
    case IngredientsApi.find_or_create_stub(name, defaults) do
      {:ok, ingredient} -> %{ingredient: ingredient, confidence: nil, reason: reason}
      {:error, _changeset} -> %{ingredient: nil, confidence: nil, reason: :unresolved}
    end
  end

  defp enrich_import_defaults(%{ingredient: nil} = resolved, _defaults), do: resolved

  defp enrich_import_defaults(resolved, []) do
    resolved
  end

  defp enrich_import_defaults(%{ingredient: ingredient} = resolved, defaults) do
    case IngredientsApi.enrich_stub_defaults(ingredient, defaults) do
      {:ok, updated} -> %{resolved | ingredient: updated}
      _ -> resolved
    end
  end

  defp selected_ingredient(%{match: %{selected_id: id}}) when is_integer(id) do
    IngredientsApi.get_ingredient(id)
  end

  defp selected_ingredient(_parsed), do: nil

  defp matched(ingredient, parsed, score, reason) do
    match = Map.get(parsed, :match) || %{}

    %{
      ingredient: ingredient,
      confidence: score || Map.get(match, :confidence),
      reason: Map.get(match, :reason) || reason
    }
  end

  defp learn_alias(nil, _name), do: :ok

  defp learn_alias(ingredient, name) do
    case IngredientsApi.learn_alias(ingredient, name) do
      {:ok, _updated} -> :ok
      _ -> :ok
    end
  end

  defp conversion(nil, _parsed, _conversions), do: {nil, :none}

  defp conversion(ingredient, parsed, conversions) do
    if parsed.grams do
      {parsed.grams, parsed.conversion_source || :explicit_grams}
    else
      IngredientsApi.grams_for(
        ingredient,
        parsed.quantity,
        parsed.unit,
        parsed.amount_dimension,
        conversions: conversions
      )
    end
  end

  defp row_raw_text(row) when is_map(row) do
    row
    |> Map.new(fn {key, value} -> {normalize_key(key), value} end)
    |> Map.get(:raw)
    |> text_or_nil()
    |> Kernel.||(row_raw_from_fields(row))
  end

  defp row_raw_text(raw) when is_binary(raw), do: raw |> Text.decode_entities() |> String.trim()
  defp row_raw_text(_raw), do: ""

  defp row_raw_from_fields(row) do
    row = Map.new(row, fn {key, value} -> {normalize_key(key), value} end)

    [row[:quantity], row[:unit], row[:name]]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> String.trim()
  end

  @row_keys %{
    "raw" => :raw,
    "raw_text" => :raw,
    "name" => :name,
    "notes" => :notes,
    "group" => :group_name,
    "group_name" => :group_name,
    "quantity" => :quantity,
    "unit" => :unit,
    "amount_dimension" => :amount_dimension,
    "measurement_components" => :measurement_components,
    "measurement_kind" => :measurement_kind,
    "grams" => :grams,
    "conversion_source" => :conversion_source,
    "match" => :match,
    "create_new" => :create_new,
    "ingredient_id" => :ingredient_id
  }

  defp normalize_key(key) when is_atom(key), do: key
  defp normalize_key(key) when is_binary(key), do: Map.get(@row_keys, key, key)
  defp normalize_key(key), do: key

  defp text_or_nil(nil), do: nil

  defp text_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp text_or_nil(_value), do: nil

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(""), do: nil
  defp decimal_or_nil(%Decimal{} = value), do: value

  defp decimal_or_nil(value) when is_number(value), do: Decimal.new(value)

  defp decimal_or_nil(value) when is_binary(value) do
    case Decimal.parse(String.replace(value, ",", ".")) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp decimal_or_nil(_value), do: nil

  defp atom_or_nil(nil), do: nil
  defp atom_or_nil(value) when is_atom(value), do: value

  defp atom_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> String.to_existing_atom(text)
    end
  rescue
    ArgumentError -> nil
  end

  defp atom_or_nil(_value), do: nil

  defp truthy?(value), do: value in [true, "true", "1", 1]

  defp blank?(value), do: text_or_nil(value) == nil

  defp do_attach_components(recipe, [], _user), do: {:ok, recipe}

  defp do_attach_components(recipe, components, user) do
    components
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, recipe}, fn {component, index}, {:ok, recipe} ->
      attrs = %{
        title: component[:title] || component["title"] || "Component",
        role: :component,
        instructions: component[:instructions] || component["instructions"],
        raw_ingredients: component[:raw_ingredients] || component["raw_ingredients"] || [],
        parent_recipe_id: recipe.id,
        public: recipe.public
      }

      with {:ok, child} <- do_create_recipe(attrs, user),
           {:ok, _link} <-
             add_link(child, %{
               to_type: :recipe,
               to_id: recipe.id,
               link_type: :component_of,
               display_order: index
             }) do
        {:cont, {:ok, recipe}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp filter_query(query, nil), do: query
  defp filter_query(query, ""), do: query

  defp filter_query(query, term) do
    key = term |> String.trim() |> String.downcase()
    where(query, [r], fragment("instr(lower(?), ?) > 0", r.title, ^key))
  end

  defp filter_role(query, nil), do: query
  defp filter_role(query, ""), do: query

  defp filter_role(query, role) do
    case role_atom(role) do
      nil -> query
      atom -> where(query, [r], r.role == ^atom)
    end
  end

  defp filter_meal_tag(query, nil), do: query
  defp filter_meal_tag(query, ""), do: query

  defp filter_meal_tag(query, "breakfast"), do: where(query, [r], r.meal_breakfast == true)
  defp filter_meal_tag(query, :breakfast), do: where(query, [r], r.meal_breakfast == true)
  defp filter_meal_tag(query, "lunch"), do: where(query, [r], r.meal_lunch == true)
  defp filter_meal_tag(query, :lunch), do: where(query, [r], r.meal_lunch == true)
  defp filter_meal_tag(query, "dinner"), do: where(query, [r], r.meal_dinner == true)
  defp filter_meal_tag(query, :dinner), do: where(query, [r], r.meal_dinner == true)
  defp filter_meal_tag(query, "snacks"), do: where(query, [r], r.meal_snacks == true)
  defp filter_meal_tag(query, :snacks), do: where(query, [r], r.meal_snacks == true)
  defp filter_meal_tag(query, _other), do: query

  defp filter_cuisine(query, nil), do: query
  defp filter_cuisine(query, ""), do: query

  defp filter_cuisine(query, cuisine) do
    where(query, [r], fragment("lower(?) = ?", r.cuisine, ^String.downcase(cuisine)))
  end

  defp filter_public(query, nil), do: query
  defp filter_public(query, true), do: where(query, [r], r.public == true)
  defp filter_public(query, false), do: where(query, [r], r.public == false)

  defp role_atom(role) when is_atom(role) do
    if role in Recipe.roles(), do: role
  end

  defp role_atom(role) when is_binary(role) do
    Enum.find(Recipe.roles(), &(Atom.to_string(&1) == role))
  end

  defp role_atom(_), do: nil

  @doc false
  def parse_ingredient(raw), do: IngredientParser.parse(raw)
end
