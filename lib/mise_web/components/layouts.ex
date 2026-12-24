defmodule MiseWeb.Layouts do
  @moduledoc """
  Application chrome.

  Desktop gets a condensed top navigation with an active state and a user menu.
  Mobile gets four daily tabs (Home / Plan / Shop / Recipes) and a More drawer
  for the secondary surfaces. Both share the same theme toggle and connection
  status. The layout never sets a reading width: each page chooses
  `page` (wide) or `page-reading`.
  """
  use MiseWeb, :html

  alias Phoenix.LiveView.JS

  # Embed all files in layouts/* within this module.
  embed_templates "layouts/*"

  @top_nav [
    {:home, "/", "Home", "hero-home"},
    {:plans, "/plans", "Plan", "hero-calendar-days"},
    {:recipes, "/recipes", "Recipes", "hero-book-open"},
    {:cookbooks, "/cookbooks", "Cookbooks", "hero-rectangle-stack"},
    {:shopping, "/shopping", "Shop", "hero-shopping-cart"},
    {:ingredients, "/pantry", "Pantry", "hero-archive-box"},
    {:chat, "/chat", "Chat", "hero-chat-bubble-left-right"},
    {:configure, "/settings/planning", "Configure", "hero-adjustments-horizontal"}
  ]

  @primary_nav [
    {:home, "/", "Home", "hero-home"},
    {:plans, "/plans", "Plan", "hero-calendar-days"},
    {:shopping, "/shopping", "Shop", "hero-shopping-cart"},
    {:recipes, "/recipes", "Recipes", "hero-book-open"}
  ]

  @secondary_nav [
    {:cookbooks, "/cookbooks", "Cookbooks", "hero-rectangle-stack"},
    {:ingredients, "/pantry", "Pantry", "hero-archive-box"},
    {:chat, "/chat", "Chat", "hero-chat-bubble-left-right"},
    {:configure, "/settings/planning", "Configure", "hero-adjustments-horizontal"}
  ]

  attr :flash, :map, required: true
  attr :current_user, :any, default: nil
  attr :current_scope, :map, default: nil
  attr :active, :any, default: nil, doc: "the active primary nav key, e.g. :plans"
  attr :wide, :boolean, default: false, doc: "let full-width cooking views use the window width"

  slot :inner_block, required: true

  def app(assigns) do
    assigns =
      assigns
      |> assign(:top_nav, @top_nav)
      |> assign(:primary_nav, @primary_nav)
      |> assign(:secondary_nav, @secondary_nav)

    ~H"""
    <a
      href="#main-content"
      class="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-50 focus:rounded focus:bg-base-100 focus:px-4 focus:py-2 focus:shadow"
    >
      Skip to content
    </a>

    <header
      :if={@current_user}
      class="sticky top-0 z-40 border-b border-base-300 bg-base-100/95 backdrop-blur"
    >
      <div class={["page flex min-h-14 items-center gap-3", @wide && "max-w-none"]}>
        <.brand_link />

        <nav class="top-nav ml-auto hidden items-center gap-0.5 lg:flex" aria-label="Main">
          <.nav_link
            :for={{key, path, label, icon} <- @top_nav}
            path={path}
            label={label}
            icon={icon}
            active={@active == key}
          />
        </nav>

        <div class="ml-auto flex items-center gap-2 lg:ml-2">
          <span :if={Mise.demo_mode?()} class="badge badge-info badge-sm">Demo</span>

          <span
            id="connection-status"
            phx-hook="ConnectionStatus"
            class="badge badge-warning badge-sm hidden gap-1"
            role="status"
            aria-live="polite"
          >
            Offline
          </span>

          <div class="hidden lg:block"><.theme_toggle /></div>

          <.user_menu current_user={@current_user} />

          <button
            type="button"
            class="btn btn-ghost btn-sm lg:hidden"
            phx-click={JS.dispatch("phx:toggle-more")}
            aria-label="Open menu"
            aria-controls="more-drawer"
            aria-expanded="false"
          >
            <span class="text-sm font-medium">More</span>
          </button>
        </div>
      </div>
    </header>

    <main
      id="main-content"
      class={[
        "page app-main py-6 sm:py-8",
        !@current_user && "py-10",
        @wide && "max-w-none"
      ]}
    >
      {render_slot(@inner_block)}
    </main>

    <.mobile_more_drawer
      :if={@current_user}
      current_user={@current_user}
      active={@active}
      secondary_nav={@secondary_nav}
    />

    <nav
      :if={@current_user}
      class="bottom-nav fixed inset-x-0 bottom-0 z-40 border-t border-base-300 bg-base-100/95 backdrop-blur lg:hidden"
      aria-label="Primary"
    >
      <div class="mx-auto grid max-w-lg grid-cols-4">
        <.link
          :for={{key, path, label, icon} <- @primary_nav}
          navigate={path}
          class="tab-link"
          aria-current={@active == key && "page"}
        >
          <span class="tab-icon">
            <.icon name={icon} class="size-5" />
          </span>
          <span>{label}</span>
        </.link>
      </div>
    </nav>

    <.flash_group flash={@flash} />
    """
  end

  attr :class, :any, default: nil

  defp brand_mark(assigns) do
    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      viewBox="0 0 48 48"
      fill="none"
      stroke="currentColor"
      stroke-width="3"
      stroke-linecap="round"
      stroke-linejoin="round"
      class={["text-primary", @class]}
      aria-hidden="true"
    >
      <path d="M15 30.5C10 28 7 23 9 18C10 14 15 13 17 16C16 10 20 7 24 7C28 7 32 10 31 16C33 13 38 14 39 18C41 23 38 28 33 30.5" />
      <path d="M15 30.5h18v7a2 2 0 0 1-2 2H17a2 2 0 0 1-2-2v-7Z" />
    </svg>
    """
  end

  defp brand_link(assigns) do
    ~H"""
    <.link navigate="/" class="flex min-h-11 items-center gap-2">
      <.brand_mark class="size-7 -translate-y-0.5" />
      <span class="font-display text-xl font-semibold tracking-tight">Mise</span>
    </.link>
    """
  end

  attr :path, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :active, :boolean, default: false

  defp nav_link(assigns) do
    ~H"""
    <.link navigate={@path} class="nav-link" aria-current={@active && "page"}>
      <.icon name={@icon} class="size-4" />
      <span>{@label}</span>
    </.link>
    """
  end

  @doc "A compact, keyboard-operable user menu."
  attr :current_user, :any, required: true

  def user_menu(assigns) do
    ~H"""
    <details class="dropdown dropdown-end">
      <summary
        class="btn btn-ghost btn-circle btn-sm"
        aria-label={"Account menu for #{@current_user.display_name}"}
      >
        <span
          class="grid size-8 place-items-center rounded-full bg-base-200 font-display text-sm font-semibold uppercase"
          aria-hidden="true"
        >
          {initial(@current_user.display_name)}
        </span>
      </summary>
      <ul class="menu dropdown-content z-50 mt-2 max-h-[min(70dvh,24rem)] w-56 overflow-y-auto overscroll-contain rounded-box border border-base-300 bg-base-100 p-2 shadow-lg">
        <li class="menu-title">
          <span class="truncate">{@current_user.display_name}</span>
          <span class="truncate text-xs font-normal muted">{@current_user.email}</span>
        </li>
        <li>
          <.link navigate={~p"/settings/planning"} phx-click={JS.dispatch("phx:close-menus")}>
            Configure
          </.link>
        </li>
        <li :if={Mise.Accounts.admin?(@current_user)}>
          <.link navigate={~p"/admin/users"} phx-click={JS.dispatch("phx:close-menus")}>Household</.link>
        </li>
        <li><a href={~p"/browse"} target="_blank" rel="noopener">Public browse</a></li>
        <li class="menu-title"><span>Theme</span></li>
        <li class="px-2 pb-1"><.theme_toggle class="w-full" /></li>
        <li class="mt-1 border-t border-base-200 pt-1">
          <form action={~p"/logout"} method="post">
            <input type="hidden" name="_method" value="delete" />
            <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
            <button type="submit" class="w-full text-left" aria-label="Sign out">Sign out</button>
          </form>
        </li>
      </ul>
    </details>
    """
  end

  # A native checkbox keeps the More drawer instant: it paints in the next frame
  # and never waits for a server round-trip.
  attr :current_user, :any, required: true
  attr :active, :any, default: nil
  attr :secondary_nav, :list, required: true

  defp mobile_more_drawer(assigns) do
    ~H"""
    <input
      type="checkbox"
      id="more-drawer"
      class="peer sr-only"
      aria-label="More menu toggle"
      tabindex="-1"
    />

    <label
      for="more-drawer"
      class="fixed inset-0 z-40 hidden bg-black/40 peer-checked:block lg:peer-checked:hidden"
      aria-label="Close menu"
    ></label>

    <aside
      id="more-drawer-panel"
      class="more-drawer-panel fixed inset-y-0 right-0 z-50 w-[min(20rem,88vw)] translate-x-full overflow-y-auto overscroll-contain border-l border-base-300 bg-base-100 p-4 shadow-2xl peer-checked:translate-x-0 lg:hidden"
      aria-label="More"
      aria-hidden="true"
      inert
    >
      <div class="flex items-center justify-between">
        <p class="display-lg">More</p>
        <button
          type="button"
          class="btn btn-ghost btn-circle btn-sm"
          phx-click={JS.dispatch("phx:close-more")}
          aria-label="Close menu"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </div>

      <nav class="mt-4 space-y-1">
        <.link
          :for={{key, path, label, icon} <- @secondary_nav}
          navigate={path}
          class="nav-link w-full"
          phx-click={JS.dispatch("phx:close-more")}
          aria-current={@active == key && "page"}
        >
          <.icon name={icon} class="size-5" />
          <span>{label}</span>
        </.link>
        <.link
          :if={Mise.Accounts.admin?(@current_user)}
          navigate={~p"/admin/users"}
          class="nav-link w-full"
          phx-click={JS.dispatch("phx:close-more")}
        >
          <.icon name="hero-users" class="size-5" />
          <span>Household</span>
        </.link>
        <a href={~p"/browse"} class="nav-link w-full" target="_blank">
          <.icon name="hero-globe-alt" class="size-5" />
          <span>Public browse</span>
        </a>
      </nav>

      <div class="mt-6 space-y-3 border-t border-base-200 pt-4">
        <div>
          <p class="eyebrow mb-2">Theme</p>
          <.theme_toggle />
        </div>
        <div class="text-sm muted">
          <p class="font-medium text-base-content">{@current_user.display_name}</p>
          <p class="truncate">{@current_user.email}</p>
        </div>
        <form action={~p"/logout"} method="post">
          <input type="hidden" name="_method" value="delete" />
          <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
          <button type="submit" class="btn btn-outline btn-sm w-full" aria-label="Sign out">Sign out</button>
        </form>
      </div>
    </aside>
    """
  end

  @doc """
  Minimal public chrome for `/browse` and `/r/:slug`. Read-only and personal
  data free: brand, browse, and sign-in/open-app.
  """
  attr :flash, :map, default: %{}
  attr :current_user, :any, default: nil
  attr :wide, :boolean, default: false, doc: "let recipe pages use the window width"
  slot :inner_block, required: true

  def public(assigns) do
    ~H"""
    <header class="border-b border-base-300">
      <div class={["page flex min-h-14 items-center justify-between gap-3", @wide && "max-w-none"]}>
        <.link navigate={~p"/"} class="flex min-h-11 items-center gap-2">
          <.brand_mark class="size-[26px] -translate-y-0.5" />
          <span class="font-display text-lg font-semibold">Mise</span>
        </.link>
        <nav class="flex items-center gap-1" aria-label="Public">
          <.link navigate={~p"/recipes"} class="nav-link">Recipes</.link>
          <.link
            :if={@current_user}
            navigate={~p"/"}
            class="btn btn-primary btn-sm"
          >
            Open Mise
          </.link>
          <.link :if={!@current_user} navigate={~p"/login"} class="btn btn-outline btn-sm">
            Sign in
          </.link>
        </nav>
      </div>
    </header>

    <main id="main-content" class={["page py-8 sm:py-12", @wide && "max-w-none"]}>
      {render_slot(@inner_block)}
    </main>

    <footer class="border-t border-base-300">
      <div class="page flex flex-wrap items-center justify-between gap-2 py-6 text-xs muted">
        <p>Mise · a household kitchen notebook.</p>
        <p>Recipes are public and read-only.</p>
      </div>
    </footer>

    <.flash_group flash={@flash} />
    """
  end

  @doc "Centered card layout for sign-in and setup screens."
  attr :flash, :map, required: true
  slot :inner_block, required: true

  def auth(assigns) do
    ~H"""
    <main id="main-content" class="page grid min-h-dvh place-items-center py-10">
      <div class="w-full max-w-md space-y-6">
        <div class="space-y-2 text-center">
          <div class="mx-auto flex justify-center">
            <.brand_mark class="size-11 -translate-y-0.5" />
          </div>
          <h1 class="display-xl">Mise</h1>
          <p class="text-sm muted">Everything in its place.</p>
        </div>

        {render_slot(@inner_block)}
      </div>

      <.flash_group flash={@flash} />
    </main>
    """
  end

  @doc "Shows the flash group with standard titles and content."
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        auto_hide={false}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        auto_hide={false}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Accessible light/system/dark toggle.

  The buttons carry names and `aria-pressed`; a tiny client script keeps the
  pressed state in sync with the `data-theme` attribute set before paint.
  """
  attr :class, :any, default: nil

  def theme_toggle(assigns) do
    ~H"""
    <div
      class={[
        "theme-toggle inline-flex items-center gap-0.5 rounded-full border border-base-300 bg-base-200 p-0.5",
        @class
      ]}
      role="group"
      aria-label="Color theme"
    >
      <button
        type="button"
        class="hl grid size-9 place-items-center rounded-full text-base-content/70 hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        data-theme-option="system"
        aria-label="Use system theme"
        aria-pressed="false"
        title="System theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="hl grid size-9 place-items-center rounded-full text-base-content/70 hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        data-theme-option="light"
        aria-label="Use light theme"
        aria-pressed="false"
        title="Light theme"
      >
        <.icon name="hero-sun-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="hl grid size-9 place-items-center rounded-full text-base-content/70 hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        data-theme-option="dark"
        aria-label="Use dark theme"
        aria-pressed="false"
        title="Dark theme"
      >
        <.icon name="hero-moon-micro" class="size-4" />
      </button>
    </div>
    """
  end

  defp initial(name) when is_binary(name) do
    name |> String.trim() |> String.first() || "?"
  end

  defp initial(_name), do: "?"
end
