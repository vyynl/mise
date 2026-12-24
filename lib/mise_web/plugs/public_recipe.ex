defmodule MiseWeb.Plugs.PublicRecipe do
  @moduledoc """
  Returns a 404 for an unknown public recipe slug before the LiveView mounts.

  The public recipe route stays GET-only and read-only; this plug only guards
  the lookup so missing slugs do not render an empty cook screen.
  """

  import Plug.Conn

  alias Mise.Recipes

  def init(opts), do: opts

  def call(conn, _opts) do
    case conn.path_params do
      %{"slug" => slug} ->
        if Recipes.get_recipe_by_slug(slug) do
          conn
        else
          conn
          |> put_resp_content_type("text/html")
          |> send_resp(:not_found, not_found_html())
          |> halt()
        end

      _other ->
        conn
    end
  end

  defp not_found_html do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content" />
        <meta name="theme-color" content="#faf7f2" media="(prefers-color-scheme: light)" />
        <meta name="theme-color" content="#1c1813" media="(prefers-color-scheme: dark)" />
        <title>Recipe not found · Mise</title>
        <script>
          (() => {
            const saved = localStorage.getItem("phx:theme");
            const theme = saved || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
            document.documentElement.setAttribute("data-theme", theme);
          })();
        </script>
        <style>
          :root {
            color-scheme: light;
            --base-100: oklch(97.6% 0.011 85);
            --base-200: oklch(94.4% 0.017 82);
            --base-300: oklch(88.5% 0.024 80);
            --content: oklch(24.5% 0.018 70);
            --primary: oklch(51% 0.16 38);
            --primary-content: oklch(98.5% 0.012 80);
            --muted: color-mix(in oklab, var(--content) 62%, transparent);
            --border: color-mix(in oklab, var(--content) 14%, transparent);
            --sans: "Inter", ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
            --display: "Iowan Old Style", "Palatino Linotype", "Book Antiqua", Palatino, "Source Serif 4", Georgia, serif;
            --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, "Liberation Mono", "Courier New", monospace;
          }
          :root[data-theme="dark"] {
            color-scheme: dark;
            --base-100: oklch(22.5% 0.014 70);
            --base-200: oklch(26.5% 0.016 70);
            --base-300: oklch(33% 0.019 72);
            --content: oklch(94% 0.014 85);
            --primary: oklch(70% 0.14 45);
            --primary-content: oklch(22% 0.03 40);
          }
          * { box-sizing: border-box; }
          body {
            margin: 0;
            min-height: 100dvh;
            display: flex;
            flex-direction: column;
            background: var(--base-100);
            color: var(--content);
            font-family: var(--sans);
            line-height: 1.5;
          }
          a { color: inherit; }
          code, pre { font-family: var(--mono); }
          .page {
            width: 100%;
            max-width: 42rem;
            margin-inline: auto;
            padding-inline: 1rem;
          }
          header {
            border-bottom: 1px solid var(--base-300);
          }
          header .page {
            min-height: 3.5rem;
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 1rem;
          }
          .brand {
            display: inline-flex;
            align-items: center;
            gap: 0.5rem;
            text-decoration: none;
            font-family: var(--display);
            font-size: 1.25rem;
            font-weight: 600;
            letter-spacing: -0.015em;
          }
          .brand svg { width: 1.75rem; height: 1.75rem; color: var(--primary); }
          nav { display: flex; align-items: center; gap: 0.5rem; font-size: 0.875rem; }
          .nav-link {
            text-decoration: none;
            padding: 0.4rem 0.75rem;
            border-radius: 0.5rem;
            color: var(--muted);
            transition: background-color 120ms ease, color 120ms ease;
          }
          .nav-link:hover { background: var(--base-200); color: var(--content); }
          .btn {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            min-height: 2.25rem;
            padding: 0.4rem 0.9rem;
            border-radius: 0.5rem;
            border: 1px solid var(--base-300);
            background: var(--base-100);
            text-decoration: none;
            font-size: 0.875rem;
            font-weight: 600;
            transition: background-color 120ms ease, border-color 120ms ease;
          }
          .btn:hover { background: var(--base-200); }
          .btn-primary {
            border-color: var(--primary);
            background: var(--primary);
            color: var(--primary-content);
          }
          .btn-primary:hover { filter: brightness(0.96); background: var(--primary); }
          main {
            flex: 1;
            display: grid;
            place-items: center;
            padding-block: 3rem;
          }
          .card {
            background: var(--base-100);
            border: 1px solid var(--base-300);
            border-radius: 0.75rem;
            box-shadow: 0 1px 0 color-mix(in oklab, var(--content) 6%, transparent);
            padding: 2rem;
          }
          .eyebrow {
            margin: 0;
            font-size: 0.6875rem;
            font-weight: 600;
            letter-spacing: 0.12em;
            text-transform: uppercase;
            color: var(--muted);
          }
          h1 {
            margin: 0.4rem 0 0.5rem;
            font-family: var(--display);
            font-size: clamp(1.75rem, 1.2rem + 1.6vw, 2.25rem);
            line-height: 1.15;
            letter-spacing: -0.02em;
          }
          p { margin: 0; color: var(--muted); }
          .actions { display: flex; flex-wrap: wrap; gap: 0.5rem; margin-top: 1.5rem; }
          footer {
            border-top: 1px solid var(--base-300);
            padding-block: 1.5rem;
            font-size: 0.75rem;
            color: var(--muted);
          }
          footer .page { display: flex; flex-wrap: wrap; justify-content: space-between; gap: 0.5rem; }
          @media (prefers-reduced-motion: reduce) {
            *, *::before, *::after { transition-duration: 0.01ms !important; }
          }
        </style>
      </head>
      <body>
        <header>
          <div class="page">
            <a href="/" class="brand">
              <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                <path d="M15 30.5C10 28 7 23 9 18C10 14 15 13 17 16C16 10 20 7 24 7C28 7 32 10 31 16C33 13 38 14 39 18C41 23 38 28 33 30.5" />
                <path d="M15 30.5h18v7a2 2 0 0 1-2 2H17a2 2 0 0 1-2-2v-7Z" />
              </svg>
              <span>Mise</span>
            </a>
            <nav aria-label="Public">
              <a href="/recipes" class="nav-link">Recipes</a>
              <a href="/login" class="btn">Sign in</a>
            </nav>
          </div>
        </header>
        <main>
          <div class="page">
            <section class="card">
              <p class="eyebrow">404 · Not found</p>
              <h1>Recipe not found</h1>
              <p>
                This recipe may have moved, or it was never published.
                Browse the household's public recipes to find something else to cook.
              </p>
              <div class="actions">
                <a href="/recipes" class="btn btn-primary">Browse recipes</a>
                <a href="/" class="btn">Go home</a>
              </div>
            </section>
          </div>
        </main>
        <footer>
          <div class="page">
            <p>Mise · a household kitchen notebook.</p>
            <p>Recipes are public and read-only.</p>
          </div>
        </footer>
      </body>
    </html>
    """
  end
end
