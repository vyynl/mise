# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :mise,
  ecto_repos: [Mise.Repo],
  generators: [timestamp_type: :utc_datetime],
  demo_mode: false

# Session cookies are marked Secure when PUBLIC_URL uses HTTPS. The decision is
# derived at runtime from the operator's public origin (Mise.PublicUrl), not by
# build environment, so a local HTTP deployment can still sign in.

# Configure the endpoint
config :mise, MiseWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: MiseWeb.ErrorHTML, json: MiseWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Mise.PubSub,
  live_view: [signing_salt: "hvbgDqrF"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :mise, Mise.Mailer, adapter: Swoosh.Adapters.Local

# Authentication (see docs/ADRs/0001-auth-stack.md).
#
# Sessions are opaque, hashed tokens in the Plug session cookie. Passkeys use
# WebAuthn discoverable credentials; TOTP is the alternate second factor.
config :mise, :auth,
  session_ttl_days: 60,
  setup_ttl_hours: 24,
  webauthn_user_verification: "required"

config :wax_,
  origin: "http://localhost:4000",
  rp_id: :auto,
  user_verification: "required"

# Barcode providers (Open Food Facts → USDA FDC → manual entry).
config :mise, :barcode,
  off_base_url: "https://world.openfoodfacts.org",
  usda_base_url: "https://api.nal.usda.gov",
  usda_api_key: nil

# LLM boundary (see docs/ADRs/0003-llm-boundary.md).
#
# Only `Mise.Llm` calls this configuration. The adapter is OpenAI-compatible;
# DeepSeek is the default endpoint, and any compatible provider can be used via
# `LLM_BASE_URL` / `LLM_MODEL`. Tests use the offline Fixture adapter. Pricing
# is per million tokens in integer micro-USD, so cost telemetry never uses float
# money. `vision_model` is used by cookbook-photo import, which shares the same
# key and base URL but needs a model that accepts images.
config :mise, :llm,
  adapter: Mise.Llm.OpenAiCompatible,
  api_key: nil,
  base_url: "https://api.deepseek.com",
  model: "deepseek-chat",
  vision_model: "deepseek-flash",
  timeout_ms: 30_000,
  temperature: 0.2,
  max_tokens: 900,
  cache_ttl_days: 14,
  pricing: %{
    "deepseek-chat" => %{
      input_per_million_micro_usd: 270_000,
      output_per_million_micro_usd: 1_100_000
    }
  }

# Decision-model connection using the Decisions API shape. Separately configured
# from the text/vision LLM so chat intent classification and recipe tagging can
# use any compatible endpoint via DECISION_MODEL_API_KEY,
# DECISION_MODEL_BASE_URL, DECISION_MODEL_MODEL and DECISION_MODEL_TIMEOUT_MS.
# Defaults are OpenRouter + Perplexity Decider v1.2 (stable, not the short-term
# v1.3 promo). For Flash use ~perplexity/pplx-decider-flash-latest or pin
# perplexity/pplx-decider-flash-v1.3 explicitly. Without an API key the
# rule-based/deterministic fallback is used.
config :mise, :decider,
  adapter: Mise.Llm.Decisions,
  api_key: nil,
  base_url: "https://openrouter.ai/api/v1",
  model: "perplexity/pplx-decider-v1.2",
  timeout_ms: 30_000,
  pricing: %{
    "perplexity/pplx-decider-flash-v1.3" => %{
      input_per_million_micro_usd: 10_000,
      output_per_million_micro_usd: 0
    },
    "perplexity/pplx-decider-v1.3" => %{
      input_per_million_micro_usd: 20_000,
      output_per_million_micro_usd: 0
    },
    "perplexity/pplx-decider-v1.2" => %{
      input_per_million_micro_usd: 20_000,
      output_per_million_micro_usd: 0
    },
    "~perplexity/pplx-decider-latest" => %{
      input_per_million_micro_usd: 20_000,
      output_per_million_micro_usd: 0
    },
    "~perplexity/pplx-decider-flash-latest" => %{
      input_per_million_micro_usd: 10_000,
      output_per_million_micro_usd: 0
    }
  }

config :mise, :llm_routing, %{
  "router.classify" => :decider,
  "recipe.tag" => :decider
}

# Cookbook-photo import. DeepSeek's `deepseek-flash` reads images with the same
# key and base URL as the text LLM, so the defaults below are intentionally
# empty. `LLM_VISION_*` are optional overrides for a different vision provider.
# Without a key the import page reports that photo reading is not configured and
# leaves manual entry available.
config :mise, :photo_import,
  adapter: Mise.Recipes.PhotoImport.OpenAiCompatible,
  api_key: nil,
  base_url: nil,
  model: nil,
  timeout_ms: 60_000

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  mise: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  mise: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Router confidence and observability. A low-confidence action clarifies rather
# than committing, and the turn log is pruned to this many newest rows. The chat
# surface spends this many turns per user per window; a turn can cost at most two
# model calls, so this is the flow's rate/cost budget (mise-spec.md §4). A
# non-positive `chat_turns_per_minute` disables the budget.
config :mise, :router,
  confidence_threshold: 0.7,
  turn_log_cap: 5_000,
  chat_turns_per_minute: 30,
  chat_turn_window_ms: 60_000

# Meal planner bounds. The solver is deterministic. `preferred_candidates: 0`
# means consider the full eligible catalog on the first pass (good for
# variety); callers can still pass `preferred_limit` as a test/perf seam.
config :mise, :planner,
  preferred_candidates: 0,
  max_local_search_passes: 3,
  waste_tie_grams: 50,
  frying_oil_fraction: 0.1

# Configure Oban background jobs.
#
# SQLite3 requires the Lite engine. Oban automatically selects the PG notifier
# and isolated peer mode for a single-node SQLite deployment.
config :mise, Oban,
  engine: Oban.Engines.Lite,
  repo: Mise.Repo,
  queues: [
    default: 5,
    recipes: 3,
    planner: 1,
    llm: 3,
    maintenance: 1
  ],
  # Nightly SQLite snapshot (03:00 UTC). Retention is BACKUP_RETENTION_DAYS.
  plugins: [
    {Oban.Plugins.Cron, crontab: [{"0 3 * * *", Mise.Backup.Worker}]}
  ],
  pruner: [max_age: {7, :day}]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
