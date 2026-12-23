defmodule MiseWeb.CookbookLive do
  @moduledoc """
  Public and signed-in cookbook page plus the cookbook editor.

  Anonymous visitors can only see cookbooks marked public; the page stays
  read-only. Signed-in editors manage metadata, chapters, descriptions, and
  recipe membership/order. Recipe reordering defaults to newest-first until
  explicit positions are saved.
  """

  use MiseWeb, :live_view

  import MiseWeb.RecipeComponents

  alias Mise.{Cookbooks, Recipes}

  on_mount {MiseWeb.Auth, :current_user}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Cookbooks")
     |> assign(:active, :cookbooks)
     |> assign(:cookbook, nil)
     |> assign(:contents, %{cookbook: nil, chapters: [], unassigned: []})
     |> assign(:available_recipes, [])
     |> assign(:meta_form, %{
       "title" => "",
       "description" => "",
       "image_url" => "",
       "public" => "false"
     })
     |> assign(:chapter_forms, %{})
     |> assign(:chapter_add_id, nil)
     |> assign(:chapter_add_nonce, 0)
     |> assign(:view, "grid")
     |> allow_upload(:image, MiseWeb.Uploads.image_options())}
  end

  @impl true
  def handle_params(%{"slug" => slug}, _uri, socket) do
    if connected?(socket) or socket.assigns.live_action == :show do
      load_cookbook(socket, slug)
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp load_cookbook(socket, slug) do
    case Cookbooks.get_cookbook_by_slug(slug) do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, "That cookbook no longer exists.")
         |> push_navigate(to: ~p"/cookbooks")}

      %{public: false} = cookbook when is_nil(socket.assigns.current_user) ->
        _ = cookbook

        {:noreply,
         socket
         |> put_flash(:error, "That cookbook is private.")
         |> push_navigate(to: ~p"/cookbooks")}

      cookbook ->
        contents = Cookbooks.contents(cookbook)
        member_ids = cookbook |> Cookbooks.member_recipe_ids() |> MapSet.new()

        available =
          if socket.assigns.live_action == :edit do
            Recipes.list_recipes()
            |> Enum.reject(&MapSet.member?(member_ids, &1.id))
            |> Enum.sort_by(&String.downcase(&1.title))
          else
            []
          end

        {:noreply,
         socket
         |> assign(:cookbook, cookbook)
         |> assign(:contents, contents)
         |> assign(:available_recipes, available)
         |> assign(:page_title, cookbook.title)
         |> assign_edit_forms(cookbook, contents)}
    end
  end

  defp reload(socket) do
    case socket.assigns.cookbook do
      %Cookbooks.Cookbook{id: id} ->
        case Cookbooks.get_cookbook(id) do
          nil ->
            socket
            |> put_flash(:error, "That cookbook no longer exists.")
            |> push_navigate(to: ~p"/cookbooks")

          cookbook ->
            contents = Cookbooks.contents(cookbook)
            member_ids = Cookbooks.member_recipe_ids(cookbook) |> MapSet.new()

            available =
              Recipes.list_recipes()
              |> Enum.reject(&MapSet.member?(member_ids, &1.id))
              |> Enum.sort_by(&String.downcase(&1.title))

            socket
            |> assign(:cookbook, cookbook)
            |> assign(:contents, contents)
            |> assign(:available_recipes, available)
            |> assign(:page_title, cookbook.title)
            |> assign_edit_forms(cookbook, contents)
        end

      _other ->
        socket
    end
  end

  @impl true
  def handle_event("set_view", %{"view" => view}, socket) when view in ["list", "grid"] do
    {:noreply, assign(socket, :view, view)}
  end

  def handle_event("set_view", _params, socket), do: {:noreply, socket}

  def handle_event("edit_changed", params, socket) do
    authorize_event(socket, fn socket ->
      {:noreply, merge_edit_form(socket, params)}
    end)
  end

  def handle_event("save_changes", params, socket) do
    authorize_event(socket, fn socket ->
      socket = merge_edit_form(socket, params)
      save_changes(socket)
    end)
  end

  def handle_event("delete_cookbook", _params, socket) do
    authorize_event(socket, fn socket ->
      _ = Cookbooks.delete_cookbook(socket.assigns.cookbook)

      {:noreply,
       socket
       |> put_flash(:info, "Cookbook deleted.")
       |> push_navigate(to: ~p"/cookbooks")}
    end)
  end

  def handle_event("create_chapter", %{"chapter" => params}, socket) do
    authorize_event(socket, fn socket ->
      attrs = %{
        title: params["title"] |> to_string() |> String.trim(),
        description: blank_to_nil(params["description"])
      }

      case Cookbooks.create_chapter(socket.assigns.cookbook, attrs) do
        {:ok, _chapter} ->
          {:noreply, socket |> reload() |> put_flash(:info, "Chapter added.")}

        {:error, %Ecto.Changeset{}} ->
          {:noreply, put_flash(socket, :error, "Give that chapter a title.")}
      end
    end)
  end

  def handle_event("open_chapter_add", %{"chapter_id" => id}, socket) do
    authorize_event(socket, fn socket ->
      case fetch_chapter(socket, id) do
        {:ok, chapter} ->
          {:noreply,
           socket
           |> assign(:chapter_add_id, chapter.id)
           |> assign(:chapter_add_nonce, socket.assigns.chapter_add_nonce + 1)}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "That chapter no longer exists.")}
      end
    end)
  end

  def handle_event("close_chapter_add", _params, socket) do
    authorize_event(socket, fn socket ->
      {:noreply, assign(socket, :chapter_add_id, nil)}
    end)
  end

  def handle_event("delete_chapter", %{"id" => id}, socket) do
    authorize_event(socket, &delete_chapter(&1, id))
  end

  def handle_event("reorder_chapter", %{"from" => from, "to" => to}, socket) do
    authorize_event(socket, fn socket ->
      ids = Enum.map(socket.assigns.contents.chapters, & &1.chapter.id)
      reordered = move_item(ids, parse_id(from), parse_id(to))

      case Cookbooks.reorder_chapters(socket.assigns.cookbook, reordered) do
        {:ok, _result} -> {:noreply, reload(socket)}
        {:error, _reason} -> {:noreply, put_flash(socket, :error, "Could not reorder chapters.")}
      end
    end)
  end

  def handle_event("add_recipe", %{"recipe_id" => recipe_id, "chapter_id" => chapter_id}, socket) do
    authorize_event(socket, fn socket ->
      chapter = parse_chapter_id(chapter_id)

      case Cookbooks.add_recipe(socket.assigns.cookbook, parse_id(recipe_id), chapter) do
        {:ok, _membership} ->
          {:noreply,
           socket
           |> assign(:chapter_add_id, nil)
           |> reload()
           |> put_flash(:info, "Recipe added to cookbook.")}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not add that recipe.")}
      end
    end)
  end

  def handle_event("remove_recipe", %{"recipe_id" => recipe_id}, socket) do
    authorize_event(socket, fn socket ->
      _ = Cookbooks.remove_recipe(socket.assigns.cookbook, parse_id(recipe_id))
      {:noreply, socket |> reload() |> put_flash(:info, "Recipe removed from cookbook.")}
    end)
  end

  def handle_event("move_recipe", %{"recipe_id" => recipe_id} = params, socket) do
    authorize_event(socket, fn socket ->
      chapter = parse_chapter_id(params["chapter_id"])
      recipe_id = parse_id(recipe_id)

      case Cookbooks.move_recipe(socket.assigns.cookbook, recipe_id, chapter) do
        {:ok, _membership} ->
          {:noreply,
           reorder_after_move(
             reload(socket),
             chapter,
             recipe_id,
             parse_id(params["target_recipe_id"]),
             params["placement"]
           )}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not move that recipe.")}
      end
    end)
  end

  def handle_event(
        "reorder_recipe",
        %{"section" => section, "from" => from, "to" => to},
        socket
      ) do
    authorize_event(socket, fn socket ->
      chapter_id = parse_chapter_id(section)
      recipes = recipes_in_section(socket.assigns.contents, chapter_id)
      ids = Enum.map(recipes, & &1.id)
      reordered = move_item(ids, parse_id(from), parse_id(to))

      case Cookbooks.reorder_recipes(socket.assigns.cookbook, chapter_id, reordered) do
        {:ok, _result} -> {:noreply, reload(socket)}
        {:error, _reason} -> {:noreply, put_flash(socket, :error, "Could not reorder recipes.")}
      end
    end)
  end

  defp reorder_after_move(socket, chapter_id, recipe_id, target_id, placement) do
    ids =
      socket.assigns.contents
      |> recipes_in_section(chapter_id)
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 == recipe_id))

    ordered =
      cond do
        is_integer(target_id) and target_id in ids ->
          index = Enum.find_index(ids, &(&1 == target_id))
          insert_at = if placement == "after", do: index + 1, else: index
          List.insert_at(ids, insert_at, recipe_id)

        placement == "start" ->
          [recipe_id | ids]

        true ->
          ids ++ [recipe_id]
      end

    _ = Cookbooks.reorder_recipes(socket.assigns.cookbook, chapter_id, ordered)
    reload(socket)
  end

  defp assign_edit_forms(socket, cookbook, contents) do
    meta_form = %{
      "title" => cookbook.title || "",
      "author" => cookbook.author || "",
      "description" => cookbook.description || "",
      "image_url" => cookbook.image_url || "",
      "public" => to_string(cookbook.public)
    }

    chapter_forms =
      Map.new(contents.chapters, fn entry ->
        {to_string(entry.chapter.id),
         %{
           "title" => entry.chapter.title || "",
           "description" => entry.chapter.description || ""
         }}
      end)

    socket
    |> assign(:meta_form, meta_form)
    |> assign(:chapter_forms, chapter_forms)
  end

  defp merge_edit_form(socket, params) do
    meta_form =
      case params["cookbook"] do
        %{} = values ->
          Map.merge(
            socket.assigns.meta_form,
            Map.take(values, ["title", "author", "description", "image_url", "public"])
          )

        _other ->
          socket.assigns.meta_form
      end

    chapter_forms =
      case params["chapters"] do
        %{} = values ->
          Enum.reduce(values, socket.assigns.chapter_forms, fn {id, chapter}, acc ->
            current = Map.get(acc, id, %{"title" => "", "description" => ""})

            Map.put(
              acc,
              id,
              Map.merge(current, Map.take(chapter, ["title", "description"]))
            )
          end)

        _other ->
          socket.assigns.chapter_forms
      end

    socket
    |> assign(:meta_form, meta_form)
    |> assign(:chapter_forms, chapter_forms)
  end

  defp save_changes(socket) do
    meta = socket.assigns.meta_form
    uploaded_url = MiseWeb.Uploads.consume_image(socket, :image, "cookbooks")

    attrs = %{
      title: meta["title"] |> to_string() |> String.trim(),
      author: blank_to_nil(meta["author"]),
      description: blank_to_nil(meta["description"]),
      image_url: uploaded_url || blank_to_nil(meta["image_url"]),
      public: meta["public"] == "true"
    }

    chapter_updates =
      Enum.map(socket.assigns.contents.chapters, fn entry ->
        chapter = entry.chapter
        values = Map.get(socket.assigns.chapter_forms, to_string(chapter.id), %{})

        {chapter,
         %{
           title: Map.get(values, "title", chapter.title) |> to_string() |> String.trim(),
           description: blank_to_nil(Map.get(values, "description", chapter.description))
         }}
      end)

    with {:ok, _cookbook} <- Cookbooks.update_cookbook(socket.assigns.cookbook, attrs),
         :ok <- update_all_chapters(chapter_updates) do
      {:noreply, socket |> reload() |> put_flash(:info, "Changes saved.")}
    else
      {:error, :chapter} ->
        {:noreply, put_flash(socket, :error, "Give every chapter a title before saving.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "Could not save those changes.")}
    end
  end

  defp update_all_chapters(updates) do
    Enum.reduce_while(updates, :ok, fn {chapter, attrs}, _acc ->
      case Cookbooks.update_chapter(chapter, attrs) do
        {:ok, _chapter} -> {:cont, :ok}
        {:error, %Ecto.Changeset{}} -> {:halt, {:error, :chapter}}
      end
    end)
  end

  defp chapter_value(forms, chapter_id, key, default) do
    forms
    |> Map.get(to_string(chapter_id), %{})
    |> Map.get(key, default)
    |> to_string()
  end

  defp delete_chapter(socket, id) do
    case fetch_chapter(socket, id) do
      {:ok, chapter} ->
        _ = Cookbooks.delete_chapter(chapter)
        {:noreply, socket |> reload() |> put_flash(:info, "Chapter removed.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "That chapter no longer exists.")}
    end
  end

  defp authorize_event(socket, fun) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> fun.(socket)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp fetch_chapter(socket, id) do
    case Cookbooks.get_chapter(parse_id(id)) do
      %Cookbooks.Chapter{cookbook_id: cookbook_id} = chapter
      when cookbook_id == socket.assigns.cookbook.id ->
        {:ok, chapter}

      _other ->
        {:error, :not_found}
    end
  end

  defp recipes_in_section(contents, nil), do: contents.unassigned

  defp recipes_in_section(contents, chapter_id) do
    case Enum.find(contents.chapters, &(&1.chapter.id == chapter_id)) do
      %{recipes: recipes} -> recipes
      nil -> []
    end
  end

  @impl true
  def render(assigns) do
    case {assigns.live_action, assigns.cookbook} do
      {:edit, nil} -> render_loading(assigns)
      {:edit, _cookbook} -> render_edit(assigns)
      _show -> render_show(assigns)
    end
  end

  defp render_loading(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active} wide>
      <div class="space-y-3" aria-busy="true" aria-live="polite">
        <p class="sr-only">Loading cookbook…</p>
        <div class="skeleton-line w-1/3"></div>
        <div class="skeleton-line w-2/3"></div>
      </div>
    </Layouts.app>
    """
  end

  defp render_show(assigns) do
    ~H"""
    <%= if @current_user do %>
      <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
        <.cookbook_show_body
          cookbook={@cookbook}
          contents={@contents}
          view={@view}
          signed_in?={true}
        />
      </Layouts.app>
    <% else %>
      <Layouts.public flash={@flash} current_user={@current_user}>
        <.cookbook_show_body
          cookbook={@cookbook}
          contents={@contents}
          view={@view}
          signed_in?={false}
        />
      </Layouts.public>
    <% end %>
    """
  end

  attr :cookbook, :any, required: true
  attr :contents, :map, required: true
  attr :view, :string, required: true
  attr :signed_in?, :boolean, required: true

  defp cookbook_show_body(assigns) do
    ~H"""
    <div :if={@cookbook} class="space-y-8">
      <.page_header>
        <span class="flex flex-wrap items-center gap-2">
          {@cookbook.title}
          <.badge :if={@cookbook.public} tone={:success}>public</.badge>
          <.badge :if={!@cookbook.public and @signed_in?} tone={:muted}>private</.badge>
        </span>
        <:actions>
          <.link :if={@signed_in?} navigate={~p"/cookbooks"} class="btn btn-ghost btn-sm">
            All cookbooks
          </.link>
          <.link
            :if={@signed_in?}
            navigate={~p"/cookbooks/#{@cookbook.slug}/edit"}
            class="btn btn-outline btn-sm"
          >
            Edit cookbook
          </.link>
          <button
            :if={@cookbook.public}
            type="button"
            id="cookbook-share-button"
            class="btn btn-outline btn-sm"
            phx-hook="CopyLink"
            data-copy-url={public_url(@cookbook)}
            aria-label="Copy public cookbook link"
            title="Copy public cookbook link"
          >
            <.icon name="hero-share" class="size-4" />
            <span data-copy-label>Share</span>
          </button>
        </:actions>
      </.page_header>

      <section :if={present?(@cookbook.image_url)} class="index-card overflow-hidden">
        <img
          src={@cookbook.image_url}
          alt={@cookbook.title}
          class="max-h-96 w-full object-cover"
        />
      </section>

      <section
        :if={present?(@cookbook.description)}
        class="index-card section-accent section-accent-primary p-4 sm:p-5"
      >
        <.markdown_body text={@cookbook.description} />
      </section>

      <section
        :if={present?(@cookbook.author)}
        id="cookbook-author"
        class="index-card p-4 sm:p-5"
        aria-labelledby="cookbook-author-heading"
      >
        <h2 id="cookbook-author-heading" class="eyebrow">Author</h2>
        <p class="mt-1 font-medium">{@cookbook.author}</p>
      </section>

      <nav
        :if={@contents.chapters != [] or @contents.unassigned != []}
        id="cookbook-contents"
        class="index-card p-4 sm:p-5"
        aria-label="Cookbook contents"
      >
        <div class="flex flex-wrap items-start justify-between gap-3">
          <div class="min-w-0">
            <h2 class="eyebrow">Contents</h2>
            <ol class="mt-2 space-y-1 text-sm">
              <li :for={{entry, index} <- Enum.with_index(@contents.chapters, 1)}>
                <a
                  href={"#cookbook-chapter-view-#{entry.chapter.id}"}
                  class="inline-flex items-center gap-2 rounded-field px-2 py-1 hover:bg-base-200"
                >
                  <span class="w-5 text-right text-xs tabular-nums muted">{index}.</span>
                  <span class="font-medium">{entry.chapter.title}</span>
                  <span :if={entry.recipes == []} class="text-xs muted">text</span>
                </a>
                <ul
                  :if={entry.recipes != []}
                  class="ml-7 space-y-0.5 border-l border-base-200 pl-3 text-xs"
                >
                  <li :for={recipe <- entry.recipes}>
                    <a
                      href={"#cookbook-recipe-#{recipe.id}"}
                      class="inline-flex max-w-full rounded-field px-2 py-1 text-base-content/70 hover:bg-base-200 hover:text-base-content"
                    >
                      <span class="truncate">{recipe.title}</span>
                    </a>
                  </li>
                </ul>
              </li>
              <li :if={@contents.unassigned != []}>
                <a
                  href="#cookbook-recipes"
                  class="inline-flex items-center gap-2 rounded-field px-2 py-1 hover:bg-base-200"
                >
                  <span class="w-5 text-right text-xs tabular-nums muted">•</span>
                  <span class="font-medium">Recipes</span>
                </a>
                <ul class="ml-7 space-y-0.5 border-l border-base-200 pl-3 text-xs">
                  <li :for={recipe <- @contents.unassigned}>
                    <a
                      href={"#cookbook-recipe-#{recipe.id}"}
                      class="inline-flex max-w-full rounded-field px-2 py-1 text-base-content/70 hover:bg-base-200 hover:text-base-content"
                    >
                      <span class="truncate">{recipe.title}</span>
                    </a>
                  </li>
                </ul>
              </li>
            </ol>
          </div>

          <.view_toggle
            id="cookbook-view-toggle"
            view={@view}
            view_key="cookbooks"
            label="Cookbook layout"
          />
        </div>
      </nav>

      <div :if={@contents.chapters != []} class="space-y-10">
        <section
          :for={entry <- @contents.chapters}
          id={"cookbook-chapter-view-#{entry.chapter.id}"}
          class="scroll-mt-24 space-y-4"
        >
          <header class="space-y-1">
            <h2 class="font-display text-2xl font-semibold">{entry.chapter.title}</h2>
            <.markdown_body
              :if={present?(entry.chapter.description)}
              text={entry.chapter.description}
              class="text-sm opacity-85"
            />
            <p
              :if={entry.recipes == [] and not present?(entry.chapter.description)}
              class="text-sm muted"
            >
              No recipes in this chapter yet.
            </p>
          </header>
          <.recipe_collection
            recipes={entry.recipes}
            view={@view}
            signed_in?={@signed_in?}
          />
        </section>
      </div>

      <section :if={@contents.unassigned != []} id="cookbook-recipes" class="scroll-mt-24 space-y-4">
        <h2
          :if={@contents.chapters != []}
          class="font-display text-2xl font-semibold"
        >
          Recipes
        </h2>
        <.recipe_collection
          recipes={@contents.unassigned}
          view={@view}
          signed_in?={@signed_in?}
        />
      </section>

      <.empty_state
        :if={@contents.chapters == [] and @contents.unassigned == []}
        icon="hero-rectangle-stack"
        title="No recipes in this cookbook yet"
      >
        {if @signed_in?, do: "Open the editor to add recipes and chapters.", else: "Check back soon."}
        <:action>
          <.link
            :if={@signed_in?}
            navigate={~p"/cookbooks/#{@cookbook.slug}/edit"}
            class="btn btn-primary btn-sm"
          >
            Edit cookbook
          </.link>
        </:action>
      </.empty_state>
    </div>
    """
  end

  attr :recipes, :list, required: true
  attr :view, :string, required: true
  attr :signed_in?, :boolean, required: true

  defp recipe_collection(assigns) do
    ~H"""
    <div
      :if={@recipes != []}
      class={[
        if(@view == "list",
          do: "divide-y divide-base-200",
          else: "grid gap-4 sm:grid-cols-2 lg:grid-cols-3"
        )
      ]}
      data-view={@view}
      data-motion-swap
    >
      <.recipe_card
        :for={recipe <- @recipes}
        id={"cookbook-recipe-#{recipe.id}"}
        recipe={recipe}
        layout={@view}
        mode={if @signed_in?, do: :app, else: :public}
        heading_level={3}
        show_public_badge={false}
      />
    </div>
    """
  end

  defp render_edit(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active} wide>
      <.page_header>
        Editing {@cookbook.title}
        <:subtitle>
          Shape the cookbook introduction, chapters, and recipe order.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/cookbooks"} class="btn btn-ghost btn-sm">All cookbooks</.link>
          <.link navigate={~p"/cookbooks/#{@cookbook.slug}"} class="btn btn-outline btn-sm">
            View cookbook
          </.link>
          <button
            type="button"
            class="btn btn-primary btn-sm"
            phx-click="save_changes"
            phx-disable-with="Saving…"
          >
            Save changes
          </button>
        </:actions>
      </.page_header>

      <div class="mt-6 space-y-6">
        <div class="grid gap-6 lg:grid-cols-[minmax(0,1.5fr)_minmax(0,1fr)]">
          <.section_card
            title="Cookbook details"
            class="section-accent section-accent-primary h-full"
          >
            <:actions>
              <.badge :if={@cookbook.public} tone={:success}>public</.badge>
              <.badge :if={!@cookbook.public} tone={:muted}>private</.badge>
            </:actions>
            <form
              id="cookbook-meta-form"
              phx-change="edit_changed"
              phx-submit="save_changes"
              class="space-y-3"
            >
              <.field for="cookbook-edit-title" label="Title">
                <input
                  id="cookbook-edit-title"
                  type="text"
                  name="cookbook[title]"
                  value={@meta_form["title"]}
                  required
                  maxlength="200"
                  class="input input-bordered w-full"
                />
              </.field>
              <.field
                for="cookbook-edit-author"
                label="Author"
                hint="Optional. Shown as the cookbook author."
              >
                <input
                  id="cookbook-edit-author"
                  type="text"
                  name="cookbook[author]"
                  value={@meta_form["author"]}
                  maxlength="200"
                  placeholder="Your name or household"
                  class="input input-bordered w-full"
                />
              </.field>
              <.image_upload_field
                id="cookbook-edit-image"
                name="cookbook[image_url]"
                label="Cover image URL"
                value={@meta_form["image_url"]}
                upload={@uploads.image}
                hint="Paste an image URL or upload a cover image (JPEG, PNG, or WebP, up to 8 MB)."
              />
              <.field
                for="cookbook-edit-description"
                label="Introduction"
                hint="Optional. Markdown supported. Shown above the cookbook chapters."
              >
                <.markdown_textarea
                  id="cookbook-edit-description"
                  name="cookbook[description]"
                  value={@meta_form["description"]}
                  rows={4}
                />
              </.field>
              <.checkbox_field
                id="cookbook-edit-public"
                name="cookbook[public]"
                label="Publish cookbook"
                checked={@meta_form["public"] == "true"}
                hint="Public cookbooks are read-only and can be opened without signing in."
              />
              <div class="form-actions justify-start">
                <button
                  type="button"
                  class="btn btn-ghost btn-sm text-error"
                  phx-click="delete_cookbook"
                  data-confirm={"Delete #{@cookbook.title}? Recipes themselves are not deleted."}
                >
                  <.icon name="hero-trash" class="size-4" /> Delete cookbook
                </button>
              </div>
            </form>
          </.section_card>

          <.section_card
            title="Add a recipe"
            subtitle="Pick a recipe and optionally a chapter. Recipes can belong to several cookbooks."
            id="add-recipes"
            class="section-accent section-accent-accent h-full"
          >
            <:actions>
              <.badge tone={:muted}>{length(@available_recipes)} available</.badge>
            </:actions>
            <.add_recipe_form
              id="add-recipe-form"
              recipe_select_id="add-recipe-select"
              chapter_select_id="add-recipe-chapter"
              available_recipes={@available_recipes}
              chapters={@contents.chapters}
            />
          </.section_card>
        </div>

        <.section_card
          title="Chapters and recipes"
          subtitle="Drag chapters or recipes to reorder. Drag a recipe into another chapter to move it."
          class="section-accent section-accent-secondary"
        >
          <:actions>
            <.badge tone={:muted}>{length(@contents.chapters)} chapters</.badge>
          </:actions>
          <div
            id="cookbook-chapters"
            class="space-y-4 rounded-box bg-base-200/40 p-3 sm:p-4"
            phx-hook="IngredientReorder"
            data-reorder-scope
            data-reorder-event="reorder_chapter"
            data-reorder-items="[data-chapter-row]"
            data-reorder-index="data-chapter-index"
          >
            <section
              :for={{entry, index} <- Enum.with_index(@contents.chapters)}
              id={"cookbook-chapter-#{entry.chapter.id}"}
              data-chapter-row
              data-chapter-index={index}
              draggable="true"
              class="space-y-3 rounded-box border border-base-300 bg-base-100 p-3 shadow-sm sm:p-4"
            >
              <div class="flex items-center justify-between gap-2 border-b border-base-200 pb-2">
                <p class="eyebrow">Chapter {index + 1}</p>
                <div class="flex items-center gap-1">
                  <button
                    type="button"
                    class="btn btn-ghost btn-xs"
                    phx-click={
                      JS.push("open_chapter_add", value: %{chapter_id: entry.chapter.id})
                      |> open_drawer("chapter-add-recipe")
                    }
                    aria-label={"Add recipe to #{entry.chapter.title}"}
                    title="Add recipe to this chapter"
                  >
                    <.icon name="hero-plus" class="size-3.5" /> Add recipe
                  </button>
                  <button
                    type="button"
                    class="btn btn-ghost btn-xs text-error"
                    phx-click="delete_chapter"
                    phx-value-id={entry.chapter.id}
                    data-confirm={"Delete chapter #{entry.chapter.title}? Its recipes stay in the cookbook."}
                    aria-label={"Delete chapter #{entry.chapter.title}"}
                    title="Delete chapter"
                  >
                    <.icon name="hero-trash" class="size-3.5" /> Remove
                  </button>
                </div>
              </div>
              <div class="flex items-start gap-2">
                <span
                  class="drag-handle-hit mt-6"
                  draggable="true"
                  data-drag-handle
                  role="button"
                  tabindex="0"
                  aria-label={"Drag chapter #{entry.chapter.title} to reorder"}
                  title="Drag to reorder chapter"
                ></span>
                <form
                  id={"chapter-form-#{entry.chapter.id}"}
                  phx-change="edit_changed"
                  phx-submit="save_changes"
                  class="min-w-0 flex-1 space-y-3"
                >
                  <.field for={"chapter-title-#{entry.chapter.id}"} label="Chapter title">
                    <input
                      id={"chapter-title-#{entry.chapter.id}"}
                      type="text"
                      name={"chapters[#{entry.chapter.id}][title]"}
                      value={
                        chapter_value(@chapter_forms, entry.chapter.id, "title", entry.chapter.title)
                      }
                      required
                      maxlength="200"
                      class="input input-bordered input-sm w-full font-semibold"
                    />
                  </.field>
                  <.field
                    for={"chapter-description-#{entry.chapter.id}"}
                    label="Chapter note"
                    hint="Optional. Markdown supported. Shown under the chapter heading."
                  >
                    <.markdown_textarea
                      id={"chapter-description-#{entry.chapter.id}"}
                      name={"chapters[#{entry.chapter.id}][description]"}
                      value={
                        chapter_value(
                          @chapter_forms,
                          entry.chapter.id,
                          "description",
                          entry.chapter.description
                        )
                      }
                      rows={3}
                      tools={[
                        :bold,
                        :italic,
                        :heading,
                        :bullet_list,
                        :ordered_list,
                        :link,
                        :quote,
                        :table
                      ]}
                    />
                  </.field>
                </form>
              </div>

              <.recipe_editor_list recipes={entry.recipes} chapter_id={entry.chapter.id} />
            </section>
          </div>

          <form
            id="new-chapter-form"
            phx-submit="create_chapter"
            class="mt-4 space-y-3 rounded-box border border-dashed border-base-300 bg-base-200/20 p-3"
          >
            <.field for="new-chapter-title" label="New chapter title">
              <input
                id="new-chapter-title"
                type="text"
                name="chapter[title]"
                required
                maxlength="200"
                placeholder="Weeknight dinners"
                class="input input-bordered input-sm w-full"
              />
            </.field>
            <.field
              for="new-chapter-description"
              label="Chapter note"
              hint="Optional. Markdown supported."
            >
              <.markdown_textarea
                id="new-chapter-description"
                name="chapter[description]"
                rows={3}
                placeholder="Optional note shown under the chapter heading"
              />
            </.field>
            <div class="form-actions">
              <button type="submit" class="btn btn-outline btn-sm" phx-disable-with="Adding…">
                <.icon name="hero-plus" class="size-4" /> Add chapter
              </button>
            </div>
          </form>
        </.section_card>

        <.section_card
          title="Unassigned recipes"
          subtitle="Recipes without a chapter. Drag one here to move it out of a chapter."
          class="section-accent section-accent-secondary"
        >
          <:actions>
            <.badge tone={:muted}>{length(@contents.unassigned)} recipes</.badge>
          </:actions>
          <.recipe_editor_list recipes={@contents.unassigned} chapter_id={nil} />
        </.section_card>

        <div class="form-actions">
          <button
            type="button"
            class="btn btn-primary"
            phx-click="save_changes"
            phx-disable-with="Saving…"
          >
            Save changes
          </button>
        </div>

        <.drawer id="chapter-add-recipe" title="Add a recipe">
          <div
            :if={@chapter_add_id}
            id={"chapter-add-recipe-open-#{@chapter_add_nonce}"}
            phx-mounted={open_drawer("chapter-add-recipe")}
          >
          </div>
          <p
            :if={@chapter_add_id}
            class="mb-3 text-sm muted"
          >
            Adding to
            <span class="font-medium text-base-content">
              {chapter_add_title(@contents, @chapter_add_id)}
            </span>
          </p>
          <p class="mb-3 text-sm muted">
            Pick a recipe and optionally a chapter. Recipes can belong to several cookbooks.
          </p>
          <.add_recipe_form
            id="chapter-add-recipe-form"
            recipe_select_id="chapter-add-recipe-select"
            chapter_select_id="chapter-add-recipe-chapter"
            available_recipes={@available_recipes}
            chapters={@contents.chapters}
            selected_chapter_id={@chapter_add_id}
            close_drawer_id="chapter-add-recipe"
          />
          <:footer>
            <div class="flex justify-end gap-2">
              <button
                type="button"
                class="btn btn-ghost btn-sm"
                phx-click={JS.push("close_chapter_add") |> close_drawer("chapter-add-recipe")}
              >
                Cancel
              </button>
            </div>
          </:footer>
        </.drawer>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :recipe_select_id, :string, required: true
  attr :chapter_select_id, :string, required: true
  attr :available_recipes, :list, required: true
  attr :chapters, :list, required: true
  attr :selected_chapter_id, :any, default: nil
  attr :close_drawer_id, :string, default: nil

  defp add_recipe_form(assigns) do
    ~H"""
    <form id={@id} phx-submit="add_recipe" class="space-y-3">
      <.field for={@recipe_select_id} label="Recipe">
        <select
          id={@recipe_select_id}
          name="recipe_id"
          required
          class="select select-bordered select-sm w-full"
        >
          <option value="">Choose a recipe…</option>
          <option :for={recipe <- @available_recipes} value={recipe.id}>
            {recipe.title}
          </option>
        </select>
      </.field>
      <.field for={@chapter_select_id} label="Chapter">
        <select
          id={@chapter_select_id}
          name="chapter_id"
          class="select select-bordered select-sm w-full"
        >
          <option value="">Unassigned</option>
          <option
            :for={entry <- @chapters}
            value={entry.chapter.id}
            selected={@selected_chapter_id == entry.chapter.id}
          >
            {entry.chapter.title}
          </option>
        </select>
      </.field>
      <div class="form-actions">
        <button
          type="submit"
          class="btn btn-primary btn-sm"
          phx-disable-with="Adding…"
          phx-click={@close_drawer_id && close_drawer(@close_drawer_id)}
        >
          <.icon name="hero-plus" class="size-4" /> Add to cookbook
        </button>
      </div>
      <div class="flex flex-wrap items-center gap-2 border-t border-base-200 pt-3">
        <span class="text-xs muted">Need a new recipe?</span>
        <.link navigate={~p"/recipes/new"} class="btn btn-outline btn-sm">
          <.icon name="hero-plus" class="size-4" /> New recipe
        </.link>
        <.link navigate={~p"/recipes/import"} class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-down-tray" class="size-4" /> Import recipe
        </.link>
      </div>
      <p :if={@available_recipes == []} class="text-xs muted">
        Every recipe is already in this cookbook.
      </p>
    </form>
    """
  end

  defp chapter_add_title(contents, chapter_id) do
    case Enum.find(contents.chapters, &(&1.chapter.id == chapter_id)) do
      %{chapter: chapter} -> chapter.title
      nil -> "chapter"
    end
  end

  attr :recipes, :list, required: true
  attr :chapter_id, :any, required: true

  defp recipe_editor_list(assigns) do
    ~H"""
    <div
      id={"recipe-editor-#{@chapter_id || "unassigned"}"}
      class="min-h-14 space-y-1 rounded-field border border-dashed border-base-300 bg-base-200/30 p-2"
      phx-hook="IngredientReorder"
      data-reorder-scope
      data-reorder-event="reorder_recipe"
      data-reorder-move-event="move_recipe"
      data-reorder-accept="move_recipe"
      data-reorder-items="[data-recipe-row]"
      data-reorder-index="data-recipe-index"
      data-reorder-section={@chapter_id || "unassigned"}
    >
      <p :if={@recipes != []} class="px-1 text-xs muted">
        Drag to reorder or move to another chapter. New recipes start newest-first.
      </p>
      <div
        :for={{recipe, index} <- Enum.with_index(@recipes)}
        data-recipe-row
        data-recipe-index={index}
        data-move-id={recipe.id}
        draggable="true"
        class="flex flex-wrap items-center gap-2 rounded-field border border-base-200 bg-base-100 px-1 py-1.5 transition hover:border-primary/40"
      >
        <span
          class="drag-handle-hit"
          draggable="true"
          data-drag-handle
          role="button"
          tabindex="0"
          aria-label={"Drag #{recipe.title} to reorder"}
          title="Drag to reorder or move chapter"
        ></span>
        <span class="min-w-0 flex-1 truncate text-sm font-medium">{recipe.title}</span>
        <button
          type="button"
          class="btn btn-ghost btn-xs text-error"
          phx-click="remove_recipe"
          phx-value-recipe-id={recipe.id}
          aria-label={"Remove #{recipe.title} from cookbook"}
          title="Remove from cookbook"
          data-confirm={"Remove #{recipe.title} from this cookbook?"}
        >
          <.icon name="hero-x-mark" class="size-3.5" />
        </button>
      </div>
      <p :if={@recipes == []} class="px-1 py-2 text-xs muted">
        No recipes here yet. Drag a recipe in, or use Add a recipe.
      </p>
    </div>
    """
  end

  defp public_url(cookbook) do
    String.trim_trailing(MiseWeb.Endpoint.url(), "/") <> ~p"/cookbooks/#{cookbook.slug}"
  end

  defp move_item(items, from, to)
       when is_integer(from) and is_integer(to) and from != to and
              from >= 0 and from < length(items) and to >= 0 and to < length(items) do
    {item, rest} = List.pop_at(items, from)
    List.insert_at(rest, to, item)
  end

  defp move_item(items, _from, _to), do: items

  defp parse_id(nil), do: nil
  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp parse_chapter_id(nil), do: nil
  defp parse_chapter_id(""), do: nil
  defp parse_chapter_id("unassigned"), do: nil
  defp parse_chapter_id(id), do: parse_id(id)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      text -> text
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
