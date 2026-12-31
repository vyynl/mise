import Config

config :mise, :demo_mode, System.get_env("DEMO_MODE") == "true"

non_empty_env = fn name ->
  case System.get_env(name) do
    nil -> nil
    "" -> nil
    value -> value
  end
end

integer_env = fn name, default ->
  case non_empty_env.(name) do
    nil -> default
    value -> String.to_integer(value)
  end
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/mise start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :mise, MiseWeb.Endpoint, server: true
end

# The only externally meaningful address. Mise does not manage TLS, DNS,
# tunnels or reverse proxies; PUBLIC_URL tells it what URL to generate and
# whether cookies must be Secure. See docs/DEPLOYMENT.md and ADR 0013.
public_url =
  case System.get_env("PUBLIC_URL") do
    nil ->
      if config_env() == :prod do
        raise """
        environment variable PUBLIC_URL is missing.

        Set it to the address users type, for example:
            PUBLIC_URL=https://mise.example.com
            PUBLIC_URL=http://localhost:4000
        """
      else
        "http://localhost:4000"
      end

    value ->
      value
  end

public = Mise.PublicUrl.parse!(public_url)

config :mise, :public_url, public

http_options =
  [port: String.to_integer(System.get_env("PORT", "4000"))] ++
    if config_env() != :prod and System.get_env("CODESPACES") == "true" do
      [ip: {0, 0, 0, 0}]
    else
      []
    end

config :mise, MiseWeb.Endpoint,
  url: Mise.PublicUrl.endpoint_options(public),
  http: http_options

if config_env() != :test do
  config :mise, :barcode,
    off_base_url: non_empty_env.("OPEN_FOOD_FACTS_BASE_URL") || "https://world.openfoodfacts.org",
    usda_base_url: non_empty_env.("USDA_FDC_BASE_URL") || "https://api.nal.usda.gov",
    usda_api_key: non_empty_env.("USDA_FDC_API_KEY")

  # Provider settings are environment-driven, but the adapter and pricing keep
  # their config.exs values. The key is read at call time, so a missing key is a
  # typed `{:error, :missing_api_key}` rather than a boot failure.
  config :mise,
         :llm,
         Keyword.merge(Application.get_env(:mise, :llm, []),
           api_key: non_empty_env.("LLM_API_KEY"),
           base_url: non_empty_env.("LLM_BASE_URL") || "https://api.deepseek.com",
           model: non_empty_env.("LLM_MODEL") || "deepseek-chat",
           vision_model: non_empty_env.("LLM_VISION_MODEL") || "deepseek-flash",
           timeout_ms: integer_env.("LLM_TIMEOUT_MS", 30_000),
           cache_ttl_days: integer_env.("LLM_CACHE_TTL_DAYS", 14)
         )

  config :mise,
         :decider,
         Keyword.merge(Application.get_env(:mise, :decider, []),
           api_key: non_empty_env.("DECISION_MODEL_API_KEY"),
           base_url:
             non_empty_env.("DECISION_MODEL_BASE_URL") ||
               "https://openrouter.ai/api/v1",
           model:
             non_empty_env.("DECISION_MODEL_MODEL") ||
               "perplexity/pplx-decider-v1.2",
           timeout_ms: integer_env.("DECISION_MODEL_TIMEOUT_MS", 30_000)
         )

  config :mise,
         :photo_import,
         Keyword.merge(Application.get_env(:mise, :photo_import, []),
           api_key: non_empty_env.("LLM_VISION_API_KEY"),
           base_url: non_empty_env.("LLM_VISION_BASE_URL")
         )
end

if config_env() != :prod do
  config :wax_,
    origin: public.url,
    rp_id: :auto,
    user_verification: "required"

  config :mise, :oauth,
    github: [
      client_id: System.get_env("GITHUB_CLIENT_ID"),
      client_secret: System.get_env("GITHUB_CLIENT_SECRET"),
      redirect_uri: Mise.PublicUrl.oauth_redirect(public, "github")
    ],
    google: [
      client_id: System.get_env("GOOGLE_CLIENT_ID"),
      client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
      redirect_uri: Mise.PublicUrl.oauth_redirect(public, "google")
    ]
end

if config_env() == :prod do
  database_path =
    System.get_env("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      For example: /etc/mise/mise.db
      """

  config :mise, Mise.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5"),
    journal_mode: :wal,
    busy_timeout: 5_000

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # WebAuthn binds credentials to the public origin; OAuth callbacks must be
  # registered at the same origin. Both derive from PUBLIC_URL.
  config :wax_,
    origin: public.url,
    rp_id: :auto,
    user_verification: "required"

  # Optional OAuth providers. Unconfigured providers are hidden in the UI.
  config :mise, :oauth,
    github: [
      client_id: System.get_env("GITHUB_CLIENT_ID"),
      client_secret: System.get_env("GITHUB_CLIENT_SECRET"),
      redirect_uri: Mise.PublicUrl.oauth_redirect(public, "github")
    ],
    google: [
      client_id: System.get_env("GOOGLE_CLIENT_ID"),
      client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
      redirect_uri: Mise.PublicUrl.oauth_redirect(public, "google")
    ]

  config :mise, MiseWeb.Endpoint,
    http: [
      # Bind on all IPv4 interfaces inside the container. Routing, TLS and
      # exposure are the operator's concern; see docs/DEPLOYMENT.md. IPv4-only
      # avoids a boot failure on hosts with IPv6 disabled.
      ip: {0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # TLS is terminated by the operator's reverse proxy (or not at all for a
  # local-only run). Mise sends HSTS when PUBLIC_URL is https; it does not
  # redirect HTTP to HTTPS.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :mise, Mise.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
