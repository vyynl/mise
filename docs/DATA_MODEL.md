# Data model

Only tables that exist in migrations are listed. Types are SQLite-friendly
(Ecto enums stored as strings, decimals stored as text, lists stored as JSON
text). See `priv/repo/migrations/` for the authoritative definitions.

## Accounts

| Table | Key columns | Notes |
|---|---|---|
| `users` | `email` (unique, lowercased), `display_name`, `role` (`admin`/`member`), `show_nutrition` (default false), `webauthn_user_handle` (unique, 32 bytes), `totp_secret`, `totp_confirmed_at`, `totp_last_step`, `setup_completed_at` | Admin-provisioned only. `show_nutrition` is per user and defaults off. |
| `passkeys` | `user_id`, `credential_id` (unique binary), `public_key` (serialized COSE key), `aaguid`, `sign_count`, `transports`, `last_used_at` | Multiple per user. Sign counter regression rejects the assertion. |
| `identities` | `user_id`, `provider` (`github`/`google`), `provider_uid`, unique `(provider, provider_uid)` | Linking only; an unknown identity never creates a user. |
| `user_tokens` | `user_id`, `token_hash` (SHA-256, unique), `context` (`session`/`setup`), `expires_at` | Raw tokens never stored. Setup tokens are deleted on redemption. |

## Ingredients

| Column | Notes |
|---|---|
| `canonical_name`, `name_key` (unique) | `name_key` is the normalized matching key; the display name is preserved. |
| `aliases` | JSON array of matching hints. |
| `category` | `produce`, `meat`, `cold`, `freezer`, `dry_goods`, `health_beauty`, `drinks`, `snacks`, `spices`, `baking`, `misc`. |
| `is_perishable` | Drives waste math; inferred for imported stubs. |
| `kcal`, `protein_g`, `carbs_g`, `fat_g` | Per 100g. Nullable — `nil` means unknown, not zero. |
| `density_g_per_ml` | Optional, for ml → grams conversion. |
| `source` | `off`, `usda`, `manual`, `generic_pending_review`, `manual_over_off`. |
| `default_unit`, `default_grams_per_unit` | Purchase unit for waste math (`each`/`head`/`bunch`/…). |
| `barcode` | Unique when present (8–14 digit GTIN/EAN). |

**Invariants**

1. `Ingredient.planner_macros/1` returns zero macros for every spice.
2. A recipe import creates `generic_pending_review` stubs rather than failing.
3. Rescanning a barcode updates the existing ingredient; it does not duplicate.

## Recipes

| Table | Key columns | Notes |
|---|---|---|
| `recipes` | `slug` (unique), `title`, `role`, `source_url`, `cuisine`, `chef_or_origin`, `servings`, `prep_minutes`, `cook_minutes`, `instructions`, `image_url`, `notes`, `parent_recipe_id`, `raw_ingredients` (JSON), `yield_multiplier_cooked`, `cooked_weight_per_serving_g`, `raw_weight_per_serving_g`, `public`, `created_by` | Every recipe has a public URL; `public` only gates `/browse`. |
| `recipe_ingredients` | `recipe_id`, `ingredient_id` (nullable), `raw_text`, `quantity`, `unit`, `grams`, `display_order` | `raw_text` is always preserved; the catalog link may be a pending stub. |
| `recipe_links` | `from_recipe_id`, `to_type` (`recipe`/`ingredient`), `to_id`, `link_type`, `display_order` | Unique per `(from, to_type, to_id, link_type)`. |

**Role values:** `entree`, `side`, `snack`, `breakfast`, `dessert`, `sauce`,
`bread`, `drink`, `component`.

**Link semantics**

- `component_of`: `from_recipe_id` is a genuine part of `to_id`. The parent's
  JSON-LD lists the child by title.
- `pairing`, `served_with`, `substitute`: recommendations. Rendered as links,
  excluded from `recipeIngredient` and from core ingredients.
- `to_type: ingredient` supports single-item recommendations such as "steamed
  basmati rice".

**Invariants**

1. Pairings never become `recipe_ingredients` rows.
2. Decomposition creates child recipes with `parent_recipe_id` and a
   `component_of` link only after confirmation.
3. `Recipes.portion_weight/1` returns `:unknown` when neither the cooked
   override nor raw × yield is available.
4. Recipe writes never touch `ingredients`; they call
   `Ingredients.InternalApi.find_or_create_stub/2`.

## Nutrition visibility

`users.show_nutrition` defaults to `false`. Every implemented surface hides
macro fields and macro summaries when the signed-in user has not opted in —
including the ingredient catalog and barcode confirmation screen. Provider
macros are still persisted (so an opted-in household member and the planner can
use them), but they are never rendered to a non-opted-in user. The
cross-cutting chat/planner filter is still to be built (`mise-spec.md` §6).
