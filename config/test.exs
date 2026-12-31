import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :mise, Mise.Repo,
  database: Path.expand("../mise_test.db", __DIR__),
  pool_size: 5,
  journal_mode: :wal,
  busy_timeout: 5_000,
  pool: Ecto.Adapters.SQL.Sandbox

# Oban jobs are executed explicitly in tests via Oban.Testing helpers.
config :mise, Oban, testing: :manual

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :mise, MiseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "cX8D80blPyW0xHWwz6dkU2+wrghswp/s3KqFfz3vrEcz1gZ5YNSa5FQ0BFD1xBqI",
  server: false

# In test we don't send emails
config :mise, Mise.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# No OAuth provider is configured in the test suite; identity linking is
# tested at the context boundary. WebAuthn ceremonies are exercised through
# `Mise.Accounts.WebAuthn` option builders plus synthetic verified credentials.
config :mise, :oauth, github: nil, google: nil

# Rate limiting is exercised explicitly by its own test so the suite does not
# trip over shared buckets.
config :mise, rate_limit_enabled: false

# Barcode lookups must never reach the network in tests; the closed local port
# fails fast and exercises the manual-entry fallback.
config :mise, :barcode,
  off_base_url: "http://127.0.0.1:9",
  usda_base_url: "http://127.0.0.1:9",
  usda_api_key: nil

# Recipe imports run against `Req.Test` stubs in tests.
config :mise, recipe_importer_req_options: [plug: {Req.Test, :recipe_import}]

# Photo import uses the offline fixture adapter unless a test opts into the
# OpenAI-compatible adapter through `Req.Test`.
config :mise, :photo_import,
  adapter: Mise.Recipes.PhotoImport.Fixture,
  api_key: "test-key",
  base_url: "http://127.0.0.1:9",
  model: "fixture",
  timeout_ms: 1_000,
  req_options: [plug: {Req.Test, :photo_import}]

# The LLM boundary never reaches the network in tests. The fixture adapter is
# the default; OpenAI-compatible adapter tests opt into `Req.Test` explicitly through the
# same `:llm` config.
config :mise, :llm,
  adapter: Mise.Llm.Fixture,
  api_key: "test-key",
  base_url: "http://127.0.0.1:9",
  model: "fixture",
  timeout_ms: 1_000,
  temperature: 0.0,
  max_tokens: 100,
  cache_ttl_days: 14,
  req_options: [plug: {Req.Test, :llm}],
  pricing: %{
    "fixture" => %{
      input_per_million_micro_usd: 1_000_000,
      output_per_million_micro_usd: 2_000_000
    }
  }

# The decider uses the offline fixture in tests, so classifier/tagging wiring is
# exercised without network calls.
config :mise, :decider,
  adapter: Mise.Llm.Fixture,
  api_key: "test-key",
  base_url: "http://127.0.0.1:9",
  model: "fixture",
  timeout_ms: 1_000,
  req_options: [plug: {Req.Test, :decider}],
  pricing: %{
    "fixture" => %{
      input_per_million_micro_usd: 1_000_000,
      output_per_million_micro_usd: 2_000_000
    }
  }

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
