# Architecture

**Status:** Auth, Ingredients and Recipes foundations are implemented. Planning,
shopping list, router/LLM and PWA remain (see `mise-spec.md` §7).

Mise is a Phoenix 1.8 / LiveView / Ecto / SQLite application. Domain code is
split into contexts that own their tables; cross-context writes go through
`InternalApi` modules. This document maps the implemented pieces.

## Context map

| Context | Owns (tables) | Boundary |
|---|---|---|
| `Mise.Accounts` | `users`, `passkeys`, `identities`, `user_tokens` | Public read/session API; `MiseWeb.UserAuth` and `MiseWeb.Auth` consume it |
| `Mise.Ingredients` | `ingredients` | `Mise.Ingredients.InternalApi` for recipes/planner |
| `Mise.Recipes` | `recipes`, `recipe_ingredients`, `recipe_links` | `Mise.Recipes.InternalApi` for planner/shopping |
| `Mise` (web) | — | Controllers, LiveViews, plugs; no direct table writes |

`Mise.Repo` is shared infrastructure, not a boundary. A context must not query
another context's schema; it calls the context module (reads) or its
`InternalApi` (typed cross-context writes).

## Authentication

```
browser ── passkey assertion ──▶ PasskeyLoginController ──▶ wax_ verification
                                                              │
                                       Accounts.record_passkey_use (sign counter)
                                                              │
                                                    opaque session token (cookie)
                                                              │
                                        user_tokens.token_hash (SHA-256 at rest)
```

- **Passkeys (primary).** Discoverable WebAuthn credentials. The authenticator
  returns an opaque `userHandle` stored on `users.webauthn_user_handle`, so no
  email prompt is needed. Multiple passkeys per user; removing the last factor
  is refused.
- **TOTP (alternate second factor).** `nimble_totp`; enrolment is pending until
  a code confirms the secret. The last used 30-second step is stored to block
  replay. TOTP is also the recovery-grade sign-in (`email + code`).
- **OAuth (linked identities only).** GitHub/Google via `assent`. An unknown
  identity is refused; a signed-in user can link a provider from the security
  page. OAuth logins require a TOTP code when one is enrolled.
- **No self-registration.** Administrators provision users; a single-use,
  24-hour setup link signs the user in long enough to register a passkey.
- The first administrator is provisioned out of band
  (`MISE_ADMIN_EMAIL` during `mix ecto.setup`, or `mix mise.admin`).

See [`ADRs/0001-auth-stack.md`](ADRs/0001-auth-stack.md) for why this is not
Ash or Pow.

## Ingredient ingestion

```
barcode ──▶ Barcode.lookup ──▶ Open Food Facts ──▶ USDA FDC ──▶ manual entry
                                    │                 │
                                    └─── normalized candidate ──▶ confirmation UI
                                                              │
                                              Ingredients.save_scanned/2
```

Nothing is written before confirmation. Edits to an OFF match are marked
`:manual_over_off`; USDA edits become `:manual`. Recipe imports create
`:generic_pending_review` stubs through `Ingredients.InternalApi`, so planning
is never blocked on an unknown ingredient — and the stub is visibly flagged for
review.

**Spice invariant.** `Ingredient.planner_macros/1` returns zeros for
`category: :spices` regardless of stored values, and `:unknown` (not zero) when
macros are genuinely absent.

## Recipe import and composition

```
URL ──▶ UrlGuard (SSRF guard) ──▶ Req fetch ──▶ JSON-LD parser
                                                   │
                                      JSON-LD missing? → Floki heuristic
                                                   │
                                            proposal (no writes)
                                                   │
                                   user review / component opt-in
                                                   │
                                        Recipes.commit_import/3
```

- `raw_ingredients` preserves imported text; `recipe_ingredients` is the
  structured projection (quantity, unit, resolved catalog ingredient, grams).
- **Composition graph.** `RecipeLink` distinguishes genuine `component_of`
  children from `pairing` / `served_with` / `substitute` recommendations.
  Components appear in the parent's public JSON-LD by title; recommendations are
  excluded so an external importer picks up only the core dish.
- **Decomposition never auto-commits.** A split is proposed only when the
  JSON-LD has two or more named `HowToSection`s, and the user opts in.
- **Weight model.** `cooked_weight_per_serving_g` wins; otherwise
  `raw_weight_per_serving_g * yield_multiplier_cooked`; otherwise `:unknown` —
  never guessed.

## Public surface

`/r/:slug` and `/browse` are unauthenticated and read-only. They run through a
rate-limiting plug and only define GET routes. `public` controls whether a
recipe is listed in `/browse`; every recipe still has a public URL at
`/r/:slug`, as the spec requires.

## Known limitations / follow-ups

- Setup links are redeemed by GET. Mail-gateway link prefetchers could burn a
  link before the user clicks it; a POST-confirm screen would close that gap.
- SSRF protection covers literal private hosts and every redirect hop, but not
  DNS rebinding after name resolution; network egress policy is the backstop.
- Recipe fetching is synchronous in the import LiveView. Move it to the
  `recipes` queue once imports or OCR become slow.
- Camera barcode scanning and recipe photo import are deferred to the PWA wave.
- `Secure` cookies are set in production builds; a plain-HTTP deployment on a
  non-localhost host will not retain sessions. The supported deployment is the
  Cloudflare Tunnel over HTTPS.
- TOTP secrets are stored unencrypted; database access is already game-over, but
  at-rest encryption is a possible hardening step.

## Background work

Oban runs with the SQLite-compatible Lite engine. Recipe fetching happens
synchronously in the import LiveView today; moving it to the `recipes` queue is
a follow-up when imports become long-running. Queues (`default`, `recipes`,
`planner`, `llm`, `maintenance`) are already configured.

## What is not built yet

Planner solver and waste audit, shopping list/co-presence, PWA offline outbox,
router/LLM arm, nutrition filter, deployment hardening, and the documentation
set listed in `mise-spec.md` §9 beyond the three documents here.
