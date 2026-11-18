defmodule MiseWeb.HomeLive do
  @moduledoc "Signed-in landing page and navigation hub."
  use MiseWeb, :live_view

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Mise")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <section class="space-y-2">
        <h1 class="text-3xl font-semibold">Mise</h1>
        <p class="text-sm opacity-70">
          Signed in as {@current_user.display_name} ({@current_user.email}).
        </p>
      </section>

      <section class="grid gap-4 sm:grid-cols-2">
        <.link navigate={~p"/recipes"} class="card border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">Recipes</h2>
          <p class="text-sm opacity-70">Catalog, imports, and public recipe pages.</p>
        </.link>
        <.link navigate={~p"/ingredients"} class="card border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">Ingredients</h2>
          <p class="text-sm opacity-70">Per-100g records, purchase units, barcode scans.</p>
        </.link>
        <.link navigate={~p"/plans"} class="card border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">Week plan</h2>
          <p class="text-sm opacity-70">Who eats what, who cooks, and this week's exceptions.</p>
        </.link>
        <.link navigate={~p"/shopping"} class="card border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">Shopping list</h2>
          <p class="text-sm opacity-70">What to buy, checked off together, plan items included.</p>
        </.link>
        <.link
          navigate={~p"/settings/planning"}
          class="card border border-base-300 bg-base-100 p-5"
        >
          <h2 class="font-semibold">Planning profile</h2>
          <p class="text-sm opacity-70">Skill, availability, time budgets, variety, preferences.</p>
        </.link>
        <.link navigate={~p"/settings/security"} class="card border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">Security</h2>
          <p class="text-sm opacity-70">Passkeys, authenticator codes, connected accounts.</p>
        </.link>
        <.link
          :if={Mise.Accounts.admin?(@current_user)}
          navigate={~p"/admin/users"}
          class="card border border-base-300 bg-base-100 p-5"
        >
          <h2 class="font-semibold">Household</h2>
          <p class="text-sm opacity-70">Provision users and manage access.</p>
        </.link>
      </section>

      <p class="text-xs opacity-50">
        The chat surface and offline shell arrive in the next waves.
      </p>
    </Layouts.app>
    """
  end
end
