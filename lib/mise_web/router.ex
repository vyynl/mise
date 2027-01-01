defmodule MiseWeb.Router do
  use MiseWeb, :router

  # Inline scripts/styles stay allowed because the root layout ships the
  # theme-boot script and the UI uses inline style attributes. Remote recipe
  # photos may load from http(s); LiveView needs same-origin ws/wss.
  @security_headers %{
    "content-security-policy" =>
      "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https: http:; font-src 'self'; connect-src 'self' ws: wss:; worker-src 'self'; manifest-src 'self'"
  }

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {MiseWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, @security_headers
    plug MiseWeb.Plugs.TransportSecurity
    # HTML is never stored by a browser or shared cache. The service worker also
    # refuses to cache navigations; see docs/ADRs/0010-offline-replay.md.
    plug :put_no_store
    plug MiseWeb.Plugs.FetchCurrentUser
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :put_no_store
  end

  pipeline :require_authenticated do
    plug MiseWeb.Plugs.RequireAuthenticated
  end

  pipeline :require_admin do
    plug MiseWeb.Plugs.RequireAdmin
  end

  pipeline :redirect_if_authenticated do
    plug MiseWeb.Plugs.RedirectIfAuthenticated
  end

  # Public entry points get a tight budget; a household has no legitimate need
  # to hammer the login screen.
  pipeline :auth_rate_limit do
    plug MiseWeb.Plugs.RateLimit, name: "auth", limit: 20, window_ms: 60_000
  end

  # The public recipe surface is unauthenticated by design; rate limiting is a
  # speed bump, not authorization.
  pipeline :public_surface do
    plug MiseWeb.Plugs.RateLimit, name: "public_surface", limit: 120, window_ms: 60_000
  end

  pipeline :public_recipe do
    plug MiseWeb.Plugs.PublicRecipe
  end

  # Container/orchestrator probe. Unauthenticated, no household data.
  scope "/", MiseWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end

  scope "/", MiseWeb do
    pipe_through [:browser, :redirect_if_authenticated, :auth_rate_limit]

    get "/login", SessionController, :new
    post "/login", SessionController, :create
    post "/login/two-factor", SessionController, :verify_two_factor
    post "/demo", DemoController, :create
  end

  scope "/", MiseWeb do
    pipe_through [:browser, :auth_rate_limit]

    get "/setup/:token", SetupController, :show
    get "/auth/:provider", OAuthController, :request
    get "/auth/:provider/callback", OAuthController, :callback

    post "/auth/passkey/options", PasskeyLoginController, :options
    post "/auth/passkey/login", PasskeyLoginController, :login
  end

  scope "/", MiseWeb do
    pipe_through [:browser, :public_surface]

    live "/", HomeLive, :home
    live "/recipes", RecipesLive, :index
    live "/cookbooks", CookbooksLive, :index
    live "/cookbooks/:slug", CookbookLive, :show
  end

  scope "/", MiseWeb do
    pipe_through [:browser, :public_surface, :public_recipe]

    live "/r/:slug", RecipeCookLive, :public
  end

  scope "/", MiseWeb.Public do
    pipe_through [:browser, :public_surface]

    get "/browse", BrowseController, :index
  end

  scope "/", MiseWeb do
    pipe_through [:browser, :require_authenticated]

    live "/settings/security", SecurityLive, :show
    live "/freezer", FreezerLive, :index
    live "/pantry", IngredientsLive, :index
    live "/pantry/scan", BarcodeLive, :scan
    live "/ingredients", IngredientsLive, :index
    live "/ingredients/scan", BarcodeLive, :scan
    live "/recipes/import", RecipeImportLive, :import
    live "/recipes/meal-tags", MealTagReviewLive, :index
    live "/recipes/new", RecipeLive, :new
    live "/recipes/:id/cook", RecipeCookLive, :show
    live "/recipes/:id/edit", RecipeLive, :edit
    live "/recipes/:id", RecipeLive, :show
    live "/cookbooks/:slug/edit", CookbookLive, :edit
    live "/plans", PlansLive, :index
    live "/plans/:week_start", PlanLive, :show
    live "/shopping", ShoppingLive, :index
    live "/chat", ChatLive, :index
    live "/settings/planning", PlanningLive, :edit

    delete "/logout", SessionController, :delete

    post "/settings/passkeys/options", PasskeyController, :options
    post "/settings/passkeys", PasskeyController, :register
  end

  scope "/admin", MiseWeb do
    pipe_through [:browser, :require_admin]

    live "/users", AdminLive.Users, :index
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:mise, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through [:browser, :require_admin]

      live_dashboard "/dashboard", metrics: MiseWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # A page (especially a signed-in shopping list or plan) must not survive in a
  # browser cache or shared proxy after logout. Static assets bypass the router.
  defp put_no_store(conn, _opts) do
    put_resp_header(conn, "cache-control", "no-store")
  end
end
