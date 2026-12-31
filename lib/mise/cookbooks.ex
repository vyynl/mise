defmodule Mise.Cookbooks do
  @moduledoc """
  Household cookbooks: named collections of recipes with optional ordered
  chapters, descriptions, and public read-only pages.

  This context owns `cookbooks`, `cookbook_chapters` and `cookbook_recipes`.
  Recipes are read through `Mise.Recipes.InternalApi`; cookbook writes never
  touch recipe rows directly.
  """

  import Ecto.Query

  alias Mise.Cookbooks.{Chapter, Cookbook, CookbookRecipe}
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Recipes.Slug
  alias Mise.Repo

  def list_cookbooks(opts \\ []) do
    Cookbook
    |> filter_public(opts[:public])
    |> order_by([c], desc: c.inserted_at, desc: c.id)
    |> Repo.all()
  end

  def list_public_cookbooks, do: list_cookbooks(public: true)

  def get_cookbook(id) when is_integer(id), do: Repo.get(Cookbook, id)
  def get_cookbook(_id), do: nil

  def get_cookbook_by_slug(slug) when is_binary(slug), do: Repo.get_by(Cookbook, slug: slug)
  def get_cookbook_by_slug(_slug), do: nil

  def get_cookbook_by_slug!(slug) do
    Repo.get_by!(Cookbook, slug: slug)
  end

  def create_cookbook(attrs, %Mise.Accounts.User{}) do
    insert_with_unique_slug(attrs)
  end

  def create_cookbook(_attrs, _user), do: {:error, :forbidden}

  @doc "Creates a cookbook whose contents are generated from recipe tags."
  def create_auto_cookbook(attrs, %Mise.Accounts.User{} = user) do
    attrs = Map.new(attrs)

    auto_tags =
      attrs[:auto_tags]
      |> Map.new()
      |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
      |> Map.new(fn {key, value} -> {to_string(key), value} end)

    create_cookbook(Map.merge(attrs, %{auto_tags: auto_tags}), user)
  end

  def create_auto_cookbook(_attrs, _user), do: {:error, :forbidden}

  @doc """
  Updates a cookbook. Publishing a cookbook cascades `public: true` down to
  every recipe it contains through `Mise.Recipes.InternalApi`; unpublishing
  leaves recipes public.
  """
  def update_cookbook(%Cookbook{} = cookbook, attrs) do
    Repo.transaction(fn -> update_cookbook_in_transaction(cookbook, attrs) end)
  end

  defp update_cookbook_in_transaction(cookbook, attrs) do
    case cookbook |> Cookbook.changeset(attrs) |> Repo.update() do
      {:ok, updated} ->
        maybe_publish_recipes(updated)
        updated

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  def delete_cookbook(%Cookbook{} = cookbook), do: Repo.delete(cookbook)

  @doc """
  Cookbook contents grouped into ordered chapters plus unassigned recipes.

  Each chapter includes its ordered recipes; recipes default to newest-first
  until explicit positions exist.
  """
  def contents(%Cookbook{auto_tags: auto_tags} = cookbook)
      when is_map(auto_tags) and map_size(auto_tags) > 0 do
    recipes = auto_tagged_recipes(auto_tags)

    %{
      cookbook: cookbook,
      chapters: [],
      unassigned: recipes
    }
  end

  def contents(%Cookbook{id: cookbook_id} = cookbook) do
    chapters =
      Repo.all(
        from c in Chapter,
          where: c.cookbook_id == ^cookbook_id,
          order_by: [asc: c.position, asc: c.id]
      )

    memberships =
      Repo.all(
        from cr in CookbookRecipe,
          where: cr.cookbook_id == ^cookbook_id,
          order_by: [asc: cr.position, desc: cr.inserted_at, desc: cr.id]
      )

    recipes =
      memberships
      |> Enum.map(& &1.recipe_id)
      |> RecipesApi.get_recipes()

    chapter_entries =
      Enum.map(chapters, fn chapter ->
        chapter_memberships =
          memberships
          |> Enum.filter(&(&1.chapter_id == chapter.id))
          |> Enum.map(& &1.recipe_id)

        %{
          chapter: chapter,
          recipes: recipes_for(chapter_memberships, recipes)
        }
      end)

    unassigned_memberships =
      memberships
      |> Enum.filter(&is_nil(&1.chapter_id))
      |> Enum.map(& &1.recipe_id)

    %{
      cookbook: cookbook,
      chapters: chapter_entries,
      unassigned: recipes_for(unassigned_memberships, recipes)
    }
  end

  defp auto_tagged_recipes(tags) do
    tags = Map.new(tags, fn {key, value} -> {to_string(key), value} end)

    RecipesApi.list_recipes()
    |> Enum.filter(&auto_tag_match?(&1, tags))
  end

  defp auto_tag_match?(recipe, tags) do
    auto_tag_identity_match?(recipe, tags) and auto_tag_fit_match?(recipe, tags)
  end

  defp auto_tag_identity_match?(recipe, tags) do
    cuisine_ok?(recipe, tags["cuisine"]) and
      protein_ok?(recipe, tags["main_protein"]) and
      role_ok?(recipe, tags["role"] || tags["dish_type"])
  end

  defp auto_tag_fit_match?(recipe, tags) do
    meal_ok?(recipe, tags["meal"] || tags["meal_tag"]) and
      skill_ok?(recipe, tags["max_skill"] || tags["skill"]) and
      time_ok?(recipe, tags["max_minutes"] || tags["time"])
  end

  defp cuisine_ok?(_recipe, value) when value in [nil, ""], do: true

  defp cuisine_ok?(recipe, value),
    do: String.downcase(to_string(recipe.cuisine)) == String.downcase(to_string(value))

  defp protein_ok?(_recipe, value) when value in [nil, ""], do: true

  defp protein_ok?(recipe, value),
    do: String.downcase(to_string(recipe.main_protein)) == String.downcase(to_string(value))

  defp role_ok?(_recipe, value) when value in [nil, ""], do: true
  defp role_ok?(recipe, value), do: Atom.to_string(recipe.role) == to_string(value)

  defp meal_ok?(_recipe, value) when value in [nil, ""], do: true
  defp meal_ok?(recipe, "breakfast"), do: recipe.meal_breakfast
  defp meal_ok?(recipe, "lunch"), do: recipe.meal_lunch
  defp meal_ok?(recipe, "dinner"), do: recipe.meal_dinner
  defp meal_ok?(recipe, "snacks"), do: recipe.meal_snacks
  defp meal_ok?(_recipe, _value), do: true

  defp skill_ok?(_recipe, value) when value in [nil, ""], do: true

  defp skill_ok?(recipe, value),
    do: is_integer(recipe.skill_level) and recipe.skill_level <= to_int(value)

  defp time_ok?(_recipe, value) when value in [nil, ""], do: true

  defp time_ok?(recipe, value) do
    (recipe.prep_minutes || 0) + (recipe.cook_minutes || 0) <= to_int(value)
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp to_int(_), do: 0

  defp recipes_for(ids, recipes_by_id) do
    ids
    |> Enum.map(&Map.get(recipes_by_id, &1))
    |> Enum.reject(&is_nil/1)
  end

  @doc "Cookbooks that contain a recipe."
  def list_cookbooks_for_recipe(recipe_id) when is_integer(recipe_id) do
    Repo.all(
      from c in Cookbook,
        join: cr in CookbookRecipe,
        on: cr.cookbook_id == c.id,
        where: cr.recipe_id == ^recipe_id,
        order_by: [asc: c.title]
    )
  end

  def list_cookbooks_for_recipe(_recipe_id), do: []

  @doc "Recipe ids already in a cookbook."
  def member_recipe_ids(%Cookbook{id: cookbook_id}) do
    Repo.all(
      from cr in CookbookRecipe,
        where: cr.cookbook_id == ^cookbook_id,
        select: cr.recipe_id
    )
  end

  @doc "Adds a recipe to a cookbook. Idempotent by (cookbook_id, recipe_id)."
  def add_recipe(cookbook, recipe_id, chapter_id \\ nil)

  def add_recipe(%Cookbook{} = cookbook, recipe_id, chapter_id) when is_integer(recipe_id) do
    chapter_id = normalize_chapter_id(chapter_id)

    with {:ok, recipe} <- valid_recipe(recipe_id),
         :ok <- valid_chapter(cookbook, chapter_id) do
      insert_membership(cookbook, recipe, chapter_id)
    end
  end

  def add_recipe(_cookbook, _recipe_id, _chapter_id), do: {:error, :not_found}

  defp insert_membership(cookbook, recipe, chapter_id) do
    result =
      %CookbookRecipe{}
      |> CookbookRecipe.changeset(%{
        cookbook_id: cookbook.id,
        chapter_id: chapter_id,
        recipe_id: recipe.id,
        position: 0
      })
      |> Repo.insert(on_conflict: :nothing, conflict_target: [:cookbook_id, :recipe_id])

    case result do
      {:ok, membership} ->
        maybe_publish_recipes(cookbook)
        {:ok, membership}

      {:error, _reason} = error ->
        error
    end
  end

  def remove_recipe(%Cookbook{} = cookbook, recipe_id) when is_integer(recipe_id) do
    {count, _} =
      Repo.delete_all(
        from cr in CookbookRecipe,
          where: cr.cookbook_id == ^cookbook.id and cr.recipe_id == ^recipe_id
      )

    {:ok, count}
  end

  def remove_recipe(_cookbook, _recipe_id), do: {:error, :not_found}

  def move_recipe(%Cookbook{} = cookbook, recipe_id, chapter_id) when is_integer(recipe_id) do
    chapter_id = normalize_chapter_id(chapter_id)

    with :ok <- valid_chapter(cookbook, chapter_id),
         %CookbookRecipe{} = membership <- get_membership(cookbook, recipe_id) do
      membership
      |> CookbookRecipe.changeset(%{chapter_id: chapter_id, position: 0})
      |> Repo.update()
    else
      nil -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  def move_recipe(_cookbook, _recipe_id, _chapter_id), do: {:error, :not_found}

  def create_chapter(%Cookbook{} = cookbook, attrs) do
    position = next_chapter_position(cookbook)

    %Chapter{}
    |> Chapter.changeset(
      attrs
      |> Map.new()
      |> Map.put(:cookbook_id, cookbook.id)
      |> Map.put(:position, position)
    )
    |> Repo.insert()
  end

  def update_chapter(%Chapter{} = chapter, attrs) do
    chapter
    |> Chapter.changeset(Map.take(Map.new(attrs), [:title, :description]))
    |> Repo.update()
  end

  def delete_chapter(%Chapter{} = chapter), do: Repo.delete(chapter)

  def get_chapter(id) when is_integer(id), do: Repo.get(Chapter, id)
  def get_chapter(_id), do: nil

  def reorder_chapters(%Cookbook{} = cookbook, ordered_ids) when is_list(ordered_ids) do
    ids = parse_ids(ordered_ids)
    existing_ids = Repo.all(from c in Chapter, where: c.cookbook_id == ^cookbook.id, select: c.id)

    if ids != [] and Enum.sort(ids) == Enum.sort(existing_ids) do
      persist_chapter_order(cookbook, ids)
    else
      {:error, :invalid_order}
    end
  end

  def reorder_chapters(_cookbook, _ordered_ids), do: {:error, :invalid_order}

  def reorder_recipes(%Cookbook{} = cookbook, chapter_id, ordered_recipe_ids)
      when is_list(ordered_recipe_ids) do
    normalized_chapter = normalize_chapter_id(chapter_id)
    ids = parse_ids(ordered_recipe_ids)

    existing_ids =
      Repo.all(
        from cr in CookbookRecipe,
          where: cr.cookbook_id == ^cookbook.id and cr.chapter_id == ^normalized_chapter,
          select: cr.recipe_id
      )

    if ids != [] and Enum.sort(ids) == Enum.sort(existing_ids) do
      persist_recipe_order(cookbook, normalized_chapter, ids)
    else
      {:error, :invalid_order}
    end
  end

  def reorder_recipes(_cookbook, _chapter_id, _ordered_recipe_ids), do: {:error, :invalid_order}

  defp persist_chapter_order(cookbook, ids) do
    result =
      Repo.transaction(fn ->
        ids
        |> Enum.with_index()
        |> Enum.each(&update_chapter_position(cookbook, &1))
      end)

    case result do
      {:ok, _result} -> {:ok, :reordered}
      {:error, reason} -> {:error, reason}
    end
  end

  defp update_chapter_position(cookbook, {id, index}) do
    Repo.update_all(
      from(c in Chapter, where: c.id == ^id and c.cookbook_id == ^cookbook.id),
      set: [position: index]
    )
  end

  defp persist_recipe_order(cookbook, chapter_id, recipe_ids) do
    result =
      Repo.transaction(fn ->
        recipe_ids
        |> Enum.with_index()
        |> Enum.each(&update_recipe_position(cookbook, chapter_id, &1))
      end)

    case result do
      {:ok, _result} -> {:ok, :reordered}
      {:error, reason} -> {:error, reason}
    end
  end

  defp update_recipe_position(cookbook, chapter_id, {recipe_id, index}) do
    Repo.update_all(
      from(cr in CookbookRecipe,
        where:
          cr.cookbook_id == ^cookbook.id and cr.chapter_id == ^chapter_id and
            cr.recipe_id == ^recipe_id
      ),
      set: [position: index]
    )
  end

  defp maybe_publish_recipes(%Cookbook{public: true} = cookbook) do
    cookbook
    |> member_recipe_ids()
    |> RecipesApi.publish_recipes()
  end

  defp maybe_publish_recipes(_cookbook), do: :ok

  defp valid_recipe(recipe_id) do
    case RecipesApi.get_recipe(recipe_id) do
      nil -> {:error, :not_found}
      recipe -> {:ok, recipe}
    end
  end

  defp valid_chapter(_cookbook, nil), do: :ok

  defp valid_chapter(%Cookbook{id: cookbook_id}, chapter_id) when is_integer(chapter_id) do
    if Repo.exists?(
         from c in Chapter, where: c.id == ^chapter_id and c.cookbook_id == ^cookbook_id
       ) do
      :ok
    else
      {:error, :invalid_chapter}
    end
  end

  defp valid_chapter(_cookbook, _chapter_id), do: {:error, :invalid_chapter}

  defp get_membership(cookbook, recipe_id) do
    Repo.get_by(CookbookRecipe, cookbook_id: cookbook.id, recipe_id: recipe_id)
  end

  defp next_chapter_position(cookbook) do
    max_position =
      Repo.one(
        from c in Chapter,
          where: c.cookbook_id == ^cookbook.id,
          select: max(c.position)
      )

    (max_position || -1) + 1
  end

  defp insert_with_unique_slug(attrs, attempt \\ 0) do
    attrs = Map.new(attrs)
    slug_value = attrs[:slug] || attrs["slug"] || attrs[:title] || attrs["title"] || "cookbook"
    attrs = Map.put(attrs, :slug, unique_slug(slug_value))

    case %Cookbook{} |> Cookbook.changeset(attrs) |> Repo.insert() do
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

    if Repo.exists?(from c in Cookbook, where: c.slug == ^base) do
      unique_slug(Slug.with_suffix(base))
    else
      base
    end
  end

  defp normalize_chapter_id(nil), do: nil
  defp normalize_chapter_id(""), do: nil
  defp normalize_chapter_id("unassigned"), do: nil
  defp normalize_chapter_id(id) when is_integer(id), do: id

  defp normalize_chapter_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp normalize_chapter_id(_id), do: nil

  defp parse_ids(ids) do
    ids
    |> Enum.map(&parse_id/1)
    |> Enum.reject(&is_nil/1)
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp filter_public(query, nil), do: query
  defp filter_public(query, true), do: where(query, [c], c.public == true)
  defp filter_public(query, false), do: where(query, [c], c.public == false)
end
