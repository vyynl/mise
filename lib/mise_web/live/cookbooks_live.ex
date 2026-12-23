defmodule MiseWeb.CookbooksLive do
  @moduledoc """
  Cookbook catalog.

  Signed-in users can create and manage household cookbooks. Anonymous visitors
  see only public cookbooks in the public layout, read-only.
  """

  use MiseWeb, :live_view

  alias Mise.Cookbooks

  on_mount {MiseWeb.Auth, :current_user}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    socket =
      socket
      |> assign(:page_title, "Cookbooks")
      |> assign(:active, :cookbooks)
      |> assign(:form, %{title: "", author: "", description: "", image_url: "", public: "false"})
      |> assign(:form_errors, [])
      |> allow_upload(:image, MiseWeb.Uploads.image_options())

    {:ok,
     assign_async(socket, :cookbooks, fn ->
       {:ok, %{cookbooks: list_cookbooks_for(user)}}
     end)}
  end

  @impl true
  def handle_event("form_changed", %{"cookbook" => params}, socket) do
    {:noreply, assign(socket, :form, merge_form(socket.assigns.form, params))}
  end

  def handle_event("create", %{"cookbook" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        uploaded_url = MiseWeb.Uploads.consume_image(socket, :image, "cookbooks")

        attrs = %{
          title: params["title"] |> to_string() |> String.trim(),
          author: blank_to_nil(params["author"]),
          description: blank_to_nil(params["description"]),
          image_url: uploaded_url || blank_to_nil(params["image_url"]),
          public: params["public"] == "true"
        }

        case Cookbooks.create_cookbook(attrs, user) do
          {:ok, cookbook} ->
            {:noreply,
             socket
             |> put_flash(:info, "Created #{cookbook.title}.")
             |> push_navigate(to: ~p"/cookbooks/#{cookbook.slug}/edit")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply,
             socket
             |> assign(:form, merge_form(socket.assigns.form, params))
             |> assign(:form_errors, error_messages(changeset))}
        end

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("create", _params, socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%= if @current_user do %>
      <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
        <.page_header>
          Cookbooks
          <:subtitle>
            Named collections for your household recipes. Add chapters, descriptions,
            and share cookbooks publicly when ready.
          </:subtitle>
          <:meta>
            <span>{if @cookbooks.ok?, do: length(@cookbooks.result), else: "…"} cookbook(s)</span>
          </:meta>
          <:actions>
            <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
          </:actions>
        </.page_header>

        <div class="mt-6 grid gap-6 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]">
          <.section_card title="New cookbook" subtitle="Give it a name now; add recipes next.">
            <form
              id="new-cookbook-form"
              phx-change="form_changed"
              phx-submit="create"
              class="space-y-3"
            >
              <p
                :for={message <- @form_errors}
                class="rounded-field bg-error/10 p-2 text-sm text-error"
              >
                {message}
              </p>
              <.field for="cookbook-title" label="Title">
                <input
                  id="cookbook-title"
                  type="text"
                  name="cookbook[title]"
                  value={@form.title}
                  required
                  maxlength="200"
                  placeholder="Weeknight favorites"
                  class="input input-bordered w-full"
                />
              </.field>
              <.field
                for="cookbook-author"
                label="Author"
                hint="Optional. Shown as the cookbook author."
              >
                <input
                  id="cookbook-author"
                  type="text"
                  name="cookbook[author]"
                  value={@form.author}
                  maxlength="200"
                  placeholder="Your name or household"
                  class="input input-bordered w-full"
                />
              </.field>
              <.image_upload_field
                id="cookbook-image"
                name="cookbook[image_url]"
                label="Cover image URL"
                value={@form.image_url}
                upload={@uploads.image}
                hint="Paste an image URL or upload a cover image (JPEG, PNG, or WebP, up to 8 MB)."
              />
              <.field
                for="cookbook-description"
                label="Introduction"
                hint="Optional. Markdown supported. Shown above the cookbook page when filled in."
              >
                <.markdown_textarea
                  id="cookbook-description"
                  name="cookbook[description]"
                  value={@form.description}
                  rows={4}
                  placeholder="What belongs in this cookbook?"
                />
              </.field>
              <.checkbox_field
                id="cookbook-public"
                name="cookbook[public]"
                label="Publish cookbook"
                checked={@form.public == "true"}
                hint="Public cookbooks are read-only and can be opened without signing in."
              />
              <div class="form-actions">
                <button type="submit" class="btn btn-primary btn-sm">Create cookbook</button>
              </div>
            </form>
          </.section_card>

          <.section_card title="Cookbooks">
            <div :if={!@cookbooks.ok?} aria-busy="true" class="space-y-3">
              <div :for={_ <- 1..3} class="skeleton-line w-full"></div>
            </div>

            <div
              :if={@cookbooks.ok? and @cookbooks.result != []}
              class="grid gap-4 sm:grid-cols-2"
            >
              <.cookbook_card
                :for={cookbook <- @cookbooks.result}
                cookbook={cookbook}
                signed_in={not is_nil(@current_user)}
              />
            </div>

            <.empty_state
              :if={@cookbooks.ok? and @cookbooks.result == []}
              icon="hero-rectangle-stack"
              title="No cookbooks yet"
            >
              Make one on the left and start pulling recipes into it.
            </.empty_state>
          </.section_card>
        </div>
      </Layouts.app>
    <% else %>
      <Layouts.public flash={@flash} current_user={@current_user}>
        <div class="space-y-6">
          <header class="space-y-1">
            <h1 class="display-xl">Cookbooks</h1>
            <p class="text-sm opacity-70">
              Published cookbooks from this household's kitchen. Read-only, no account needed.
            </p>
          </header>

          <div :if={!@cookbooks.ok?} aria-busy="true" class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <div :for={_ <- 1..3} class="skeleton h-48 rounded-box"></div>
          </div>

          <section
            :if={@cookbooks.ok? and @cookbooks.result == []}
            class="index-card p-6"
          >
            <p class="font-medium">No published cookbooks yet.</p>
            <p class="mt-1 text-sm opacity-70">Cookbooks marked public will appear here.</p>
          </section>

          <div
            :if={@cookbooks.ok? and @cookbooks.result != []}
            class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3"
          >
            <.cookbook_card
              :for={cookbook <- @cookbooks.result}
              cookbook={cookbook}
              signed_in={not is_nil(@current_user)}
            />
          </div>
        </div>
      </Layouts.public>
    <% end %>
    """
  end

  attr :cookbook, :any, required: true
  attr :signed_in, :boolean, required: true

  defp cookbook_card(assigns) do
    ~H"""
    <article class="cookbook-card index-card hl group relative flex h-full flex-col">
      <.link
        navigate={~p"/cookbooks/#{@cookbook.slug}"}
        class="absolute inset-0 z-0 rounded-box"
        aria-label={"Open #{@cookbook.title}"}
      >
        <span class="sr-only">Open {@cookbook.title}</span>
      </.link>
      <div :if={present?(@cookbook.image_url)} class="h-36 bg-base-200">
        <img
          src={@cookbook.image_url}
          alt=""
          loading="lazy"
          class="h-full w-full object-cover"
        />
      </div>
      <div class="pointer-events-none relative z-10 flex h-full flex-col p-5">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="font-display text-xl font-semibold">
            {@cookbook.title}
          </h2>
          <.badge :if={@cookbook.public} tone={:success}>public</.badge>
          <.badge :if={!@cookbook.public} tone={:muted}>private</.badge>
        </div>
        <p :if={present?(@cookbook.author)} class="mt-1 text-sm muted">
          By {@cookbook.author}
        </p>
        <p :if={present?(@cookbook.description)} class="mt-2 line-clamp-3 text-sm opacity-75">
          {MiseWeb.Markdown.plain_text(@cookbook.description)}
        </p>
        <div
          :if={@signed_in}
          class="pointer-events-auto relative z-20 mt-auto pt-4"
        >
          <.link
            navigate={~p"/cookbooks/#{@cookbook.slug}/edit"}
            class="btn btn-outline btn-sm"
          >
            Edit
          </.link>
        </div>
      </div>
    </article>
    """
  end

  defp list_cookbooks_for(user) do
    if user, do: Cookbooks.list_cookbooks(), else: Cookbooks.list_public_cookbooks()
  end

  defp merge_form(form, params) do
    %{
      title: params["title"] || form.title,
      author: params["author"] || form.author,
      description: params["description"] || form.description,
      image_url: params["image_url"] || form.image_url,
      public: params["public"] || form.public
    }
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      text -> text
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end
end
