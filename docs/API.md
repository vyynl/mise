# API and public surface

Mise's public surface is read-only and unauthenticated by design. Everything
else requires a session. There is no token API and no write endpoint for
unauthenticated clients.

## Public recipe page — `GET /r/:slug`

Returns HTML containing schema.org `Recipe` JSON-LD plus a human-readable page.
Every recipe has a URL, whether or not it is listed in `/browse`.

**Access:** unauthenticated, GET only. Rate limited to 120 requests/minute per
client (`CF-Connecting-IP`, falling back to the peer address). Writes to this
URL return 404; no cookie or header changes that.

### JSON-LD contract

```json
{
  "@context": "https://schema.org",
  "@type": "Recipe",
  "name": "Chicken Tikka Masala",
  "recipeIngredient": [
    "500 g chicken breast",
    "1 cup yogurt",
    "Cabbage Slaw"
  ],
  "recipeInstructions": [
    { "@type": "HowToStep", "text": "Marinate the chicken." },
    { "@type": "HowToStep", "text": "Cook until tender." }
  ],
  "recipeYield": "4 servings",
  "totalTime": "PT45M",
  "prepTime": "PT15M",
  "cookTime": "PT30M",
  "image": "https://example.com/tikka.jpg",
  "author": { "@type": "Person", "name": "Chef Ada" },
  "cuisine": "Indian",
  "url": "https://mise.example.com/r/chicken-tikka-masala"
}
```

| Field | Source | Notes |
|---|---|---|
| `name` | `recipes.title` | Always present. |
| `recipeIngredient` | core `recipe_ingredients.raw_text` + `component_of` child **titles** | `pairing` / `served_with` / `substitute` links are **excluded**, so an importer sees only the core dish. |
| `recipeInstructions` | `recipes.instructions` split on blank lines | List of `HowToStep`. Empty list when no instructions. |
| `recipeYield` | `"%{servings} servings"` | Omitted only if servings is invalid (cannot happen through validated writes). |
| `prepTime` / `cookTime` | minutes → ISO 8601 duration | Omitted when unknown. |
| `totalTime` | prep + cook | Omitted when both are unknown. |
| `image` | `image_url` | Omitted when absent. |
| `author` | `chef_or_origin` | Omitted when absent. |
| `cuisine` | `cuisine` | Omitted when absent. |
| `url` | canonical `/r/:slug` | Built from the endpoint URL. |

`</script>` sequences inside user content are escaped before embedding, so
recipe titles and instructions cannot break out of the JSON-LD block.

### Built With Science acceptance

Paste a deployed `/r/:slug` URL into Built With Science's recipe importer. The
core ingredient list and instructions should populate; paired sides should not
appear. This is a manual acceptance check (schema.org has no offline linter
that BWS trusts), documented in the spec as a release gate.

## Public browse — `GET /browse`

Unauthenticated, GET only, rate limited like `/r/:slug`.

| Query param | Behaviour |
|---|---|
| `q` | Case-insensitive substring match on recipe title. |
| `cuisine` | Exact, case-insensitive cuisine match. |
| `role` | One of `entree`, `side`, `snack`, `breakfast`, `dessert`, `sauce`, `bread`, `drink`, `component`. |

Only recipes with `public: true` are listed. Unknown filters are ignored.

## Authentication endpoints

| Route | Method | Auth | Purpose |
|---|---|---|---|
| `/login` | GET | anonymous | Passkey button, authenticator-code form, configured OAuth providers. |
| `/login` | POST | anonymous | Email + TOTP sign-in. Rate limited. |
| `/login/two-factor` | POST | pending OAuth | Completes an OAuth sign-in with TOTP. |
| `/setup/:token` | GET | anonymous | Redeems a single-use admin-issued setup link. |
| `/auth/passkey/options` | POST | anonymous | Discoverable-credential challenge. |
| `/auth/passkey/login` | POST | anonymous | Verifies an assertion, issues a session. |
| `/auth/:provider` | GET | anonymous or signed-in | Starts OAuth sign-in (anonymous) or identity linking (signed-in). |
| `/auth/:provider/callback` | GET | provider | Completes OAuth. Unknown identities are refused. |
| `/settings/passkeys/options` | POST | session | Registration challenge. |
| `/settings/passkeys` | POST | session | Stores a verified passkey. |
| `/logout` | DELETE | session | Revokes the session token server-side. |

Auth rate limit: 20 requests/minute per client on login/setup/OAuth/passkey
options. Failed sign-ins return the same message whether or not the email
exists.

## Authenticated surfaces

| Route | Purpose |
|---|---|
| `/` | Signed-in landing page. |
| `/ingredients`, `/ingredients/scan` | Catalog curation and barcode confirmation. |
| `/recipes`, `/recipes/import` | Recipe catalog, manual creation, URL import review. |
| `/settings/security` | Passkeys, TOTP enrolment, OAuth identities, profile (`show_nutrition`). |
| `/admin/users` | Admin-only provisioning, roles, nutrition flag, setup links. |

Nutrition fields are hidden throughout the UI when the signed-in user has
`show_nutrition: false`. Imported provider macros are still stored for planning;
they are never rendered to that user.
