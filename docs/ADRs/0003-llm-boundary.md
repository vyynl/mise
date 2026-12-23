# ADR 0003: LLM boundary, caching, provider swap

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §2 defines a hybrid decision model: LLMs propose,
deterministic validators commit. §8 makes the boundary explicit: only the
Router & LLM arm may call the configured provider (DeepSeek by default), and every other context asks through
`Llm.propose(action, ctx)`. §3 requires a versioned prompt registry and an
`LlmCache` keyed by intent + input fingerprint. §4 requires a nutrition
constraint on every prompt for hidden-nutrition users and a post-generation
filter. The product budget is roughly $5/month, so calls must be cached and
cost-visible.

## Decisions

### 1. One public contract, values only

`Mise.Llm.propose/2` returns `{:ok, %Proposal{}}`, `{:clarify, reason}`,
`{:blocked, reason}` or `{:error, reason}`. A proposal carries the validated
payload, confidence, source, trace id, model, prompt version, cache flag, token
counts and integer micro-USD cost.

**Why:** one function is the whole boundary. Contexts cannot accidentally build
a provider call, skip the cache, or skip the nutrition filter. No function in
this module touches `Mise.Repo` except the cache module, so "LLM writes" is a
structural impossibility rather than a convention.

**Alternative:** a `Mise.Llm.Client` with `chat/2`, `json/2`, etc. Rejected:
more surface, more ways to bypass the pipeline.

### 2. Adapter behaviour selected by configuration

`Mise.Llm.Adapter.complete/1` receives a rendered `Request` and returns a
`Response`. Dev/prod use `Mise.Llm.OpenAiCompatible` (DeepSeek by default,
any compatible endpoint by configuration); tests use `Mise.Llm.Fixture`.

**Why:** provider swaps are a config change, and the test suite is offline by
construction. The fixture adapter also supports `{:raw, string}` for malformed
JSON and `{:error, reason}` for transport tests, so failure paths are testable
without a network.

**Alternative:** branch on `Mix.env()` inside the client. Rejected: it hides the
seam and makes production code aware of tests.

### 3. Prompts are code, versioned in git

`Mise.Llm.PromptTemplate` holds `name`, `version`, `intent`, `system`,
`template`, `schema`, `required_assigns`; `Mise.Llm.Prompts` is the registry.
Placeholders are plain `{{name}}` strings, not EEx, so prompt text cannot execute
code.

**Why:** a prompt is code that needs review, tests and history. Git already
provides versioning and blame; a `prompt_templates` table would add a migration
and a runtime failure mode without improving reviewability.

**Alternative:** a database-backed registry editable at runtime. Rejected for
the MVP: it moves a security-sensitive artifact out of code review and into
data, and requires an admin UI.

### 4. Schema-constrained output, validated with an allowlist

The system prompt includes a JSON-schema-shaped description and the adapter asks
for `response_format: json_object`. `Mise.Llm.Schema` maps returned field names
to atoms through the schema's allowlist (never `String.to_atom/1`) and validates
with `NimbleOptions`. Unknown fields, wrong types and missing required fields
are errors, not silently dropped data.

**Why:** JSON mode reduces malformed output but does not guarantee shape. The
allowlist prevents atom exhaustion and extra-field smuggling at the same time.
Validation failures return bounded reasons (`:invalid_schema`,
`:unexpected_field`); NimbleOptions diagnostic text is not returned because it
can embed the model's raw value or key.

**Alternative:** a full JSON Schema library. Rejected: NimbleOptions is already
a dependency and covers the small, flat action payloads; a schema library can be
added when nested planner payloads justify it.

### 5. Cache validated output, re-check it on every read

`llm_cache` is keyed by SHA-256 of intent + rendered prompt hash + model +
nutrition mode. TTL defaults to 14 days. Only validated, filtered payloads are
stored. A hit is decoded, schema-validated and nutrition-filtered again; an
invalid or blocked entry is deleted and treated as a miss.

**Why:** nutrition mode in the key prevents a partner-filtered answer from being
served to an opted-in user (or the reverse). Re-validation means a new safety
rule or schema change applies immediately, even to old rows.

**Alternative:** cache the raw provider response and trust it. Rejected: stale
rows would outlive safety fixes.

### 6. Cost is integer micro-USD and telemetry is mandatory

Every attempt emits `[:mise, :llm, :request]` with duration, token counts,
`cost_micro_usd`, and metadata for intent, model, cache hit and outcome. Pricing
is configured per million tokens in integer micro-USD; token cost uses integer
arithmetic.

**Why:** spec §2 sets a ~$5/month ceiling. Integer money avoids float drift and
matches the project's money rule. Telemetry is the input for the cost dashboard
and the "alert if projected burn exceeds $5/month" risk item.

**Alternative:** provider-side billing only. Rejected: it is monthly, delayed,
and cannot attribute cost per intent or cache hit.

Retries are off by default. A 429 is `{:error, :rate_limited}`; the router can
clarify or retry later. This keeps a bad turn from multiplying spend.

### 7. Nutrition is applied at both ends of the call

For hidden-nutrition users the system prompt carries
`Nutrition.prompt_constraint/0`, planner context comes from
`Planning.InternalApi.current_statement_text/1` (never the raw statement
struct), and the decoded payload passes through `Nutrition.filter/2`. A block is
returned as `{:blocked, reason}`; no caller sees unfiltered model output.

**Why:** the constraint is defense in depth, the filter is the guarantee. The
safe reader prevents a frozen statement from carrying goal language into a
prompt after an opt-out.

## Addendum (cookbook photo import)

`Mise.Recipes.PhotoImport` owns one narrow read-only vision call because the
text prompt/cache contract does not carry images. It reuses `LLM_API_KEY` and
`LLM_BASE_URL` with the multimodal `deepseek-flash` model by default;
`LLM_VISION_*` can point it at another provider. Returned text is validated
against an allowlisted schema and filtered with `Nutrition.filter/2` before it
becomes the same review proposal as a URL import. The call writes nothing and
the uploaded photos are not stored, so the propose/validate/commit boundary is
unchanged.

## Consequences

- Every future model feature adds a `PromptTemplate` and a nutrition test; it
  does not add a provider call.
- `Proposal` is a value. The router maps it to a typed action and commits only
  through a validator/handler; the LLM arm cannot mutate state.
- Provider swaps (for example a fallback model when rate-limited) are config
  changes. The cache key includes the model, so fallbacks do not poison each
  other.
- The cache needs a maintenance path (`Cache.purge_expired/0`) on the
  `maintenance` queue; TTL already hides expired rows from reads.
- Prompt versions are recorded on proposals and cache entries, so a regression
  can be traced to a prompt revision.
