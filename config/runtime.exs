import Config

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

config :mise, MiseWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() != :test do
  config :mise, :barcode,
    off_base_url: System.get_env("OPEN_FOOD_FACTS_BASE_URL") || "https://world.openfoodfacts.org",
    usda_base_url: System.get_env("USDA_FDC_BASE_URL") || "https://api.nal.usda.gov",
    usda_api_key: System.get_env("USDA_FDC_API_KEY")

  # Provider settings are environment-driven, but the adapter and pricing keep
  # their config.exs values. The key is read at call time, so a missing key is a
  # typed `{:error, :missing_api_key}` rather than a boot failure.
  config :mise,
         :llm,
         Keyword.merge(Application.get_env(:mise, :llm, []),
           api_key: System.get_env("DEEPSEEK_API_KEY"),
           base_url: System.get_env("DEEPSEEK_BASE_URL") || "https://api.deepseek.com",
           model: System.get_env("DEEPSEEK_MODEL") || "deepseek-chat",
           timeout_ms: String.to_integer(System.get_env("DEEPSEEK_TIMEOUT_MS") || "30000"),
           cache_ttl_days: String.to_integer(System.get_env("LLM_CACHE_TTL_DAYS") || "14")
         )
end

if config_env() != :prod do
  config :wax_,
    origin: System.get_env("WEBAUTHN_ORIGIN") || "http://localhost:4000",
    rp_id: :auto,
    user_verification: "required"

  config :mise, :oauth,
    github: [
      client_id: System.get_env("GITHUB_CLIENT_ID"),
      client_secret: System.get_env("GITHUB_CLIENT_SECRET"),
      redirect_uri: "http://localhost:4000/auth/github/callback"
    ],
    google: [
      client_id: System.get_env("GOOGLE_CLIENT_ID"),
      client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
      redirect_uri: "http://localhost:4000/auth/google/callback"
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

  host = System.get_env("PHX_HOST") || "example.com"

  config :mise, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # WebAuthn binds credentials to the public origin. Cloudflare Tunnel terminates
  # TLS, so the app's canonical origin is https://PHX_HOST unless overridden.
  config :wax_,
    origin: System.get_env("WEBAUTHN_ORIGIN") || "https://#{host}",
    rp_id: System.get_env("WEBAUTHN_RP_ID") || :auto,
    user_verification: "required"

  # Optional OAuth providers. Unconfigured providers are hidden in the UI.
  config :mise, :oauth,
    github: [
      client_id: System.get_env("GITHUB_CLIENT_ID"),
      client_secret: System.get_env("GITHUB_CLIENT_SECRET"),
      redirect_uri: "https://#{host}/auth/github/callback"
    ],
    google: [
      client_id: System.get_env("GOOGLE_CLIENT_ID"),
      client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
      redirect_uri: "https://#{host}/auth/google/callback"
    ]

  config :mise, MiseWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :mise, MiseWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :mise, MiseWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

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
