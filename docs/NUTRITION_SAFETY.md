# Nutrition safety

Mise is not a nutrition app for people who have not opted in. A user with
`show_nutrition: false` must never see calories, macros, targets, deficits, or
judgmental food language, in the UI, in stored text, or in anything a model
writes (`mise-spec.md` §1, §4, §7 item 9). This document describes how that
claim is enforced and how it is tested.

## The hard constraint

1. Nutrition display is opt-in per user. `users.show_nutrition` defaults to
   `false`.
2. The flag gates **rendering only**. An opted-in user keeps macro-aware plans
   without seeing numbers, because the planner reads targets silently through
   `Planning.macro_targets/1`. Assumed/fallback meals follow the same rule: they
   are counted silently and rendered only in the owner's nutrition settings and
   dashboard, and only when the flag is true.
3. Every model output that can reach a hidden-nutrition user passes through
   `Mise.Nutrition.filter/2`, even when the prompt already carried a constraint.
4. A filter result is binary: safe content or a block. There is no "almost
   safe" path.

## Enforcement layers

| Layer | Mechanism | Where |
|---|---|---|
| Prompt | Strict constraint injected into every LLM system prompt for hidden users | `Nutrition.prompt_constraint/0` consumed by `Mise.Llm.propose/2` |
| Output filter | Prose rewrite → re-scan → block; structured nutrition keys block | `Mise.Nutrition.filter/2` |
| Internal payloads | Never-rendered planner pools may carry planning keys (`core_proteins`, `salt`); prose is still checked | `Mise.Nutrition.filter_internal/1`, `Mise.Llm.propose_internal/2` |
| Structured reads | Stored statement text is filtered on every read, not only on compose | `Planning.renderable_statement/2` |
| Prompt inputs | Model prompts read `Planning.InternalApi.current_statement_text/1`, never the raw statement struct | `Planning.InternalApi` |
| UI | Goal/metrics blocks are absent; goal fields are ignored server-side; values are not placed in assigns | `PlanningLive` and the planning templates |
| Home dashboard | The nutrition overview and macro progress bars exist only when `Dashboard.summary/2` returns a block for an opted-in owner; hidden users get no values or bars | `Dashboard` + `HomeLive` |
| Live updates | A flag change broadcasts on `planning:user:<id>` so idle sockets drop goal content | `Planning` + `PlanningLive` |
| Planner page | The candidate pool is never rendered; the week summary is rendered on demand with the fresh flag, and a flag broadcast clears it | `PlanLive` + `Planner.Narrative` |
| Assumed meals | Fallback macros are planner input only. The settings section and dashboard overview render only when `show_nutrition` is true; shared plan, shopping, chat and public views never receive them | `PlanningLive`, `Dashboard`, `Planner.AssumedIntake` |
| Chat prose | `qa.general` covers broad food and health questions and follows the appended nutrition constraint for hidden viewers; answers are output-filtered before safe Markdown rendering; card/clarify text is filtered again with the viewer's flag | `MiseWeb.ChatLive` + `Mise.Llm` |
| Chat history | Recent conversation turns are role-allowlisted, capped, truncated, and nutrition-filtered at the LLM boundary before entering a prompt for a hidden viewer | `Mise.Llm` |
| Chat cards | Only typed results render: dish names, portions, waste counts, shopping rows. No planner pool, candidate tags or macro field | `Mise.Router.Handlers` + `ChatLive` |
| Chat flag change | A `planning:user:<id>` broadcast clears model prose from the open conversation | `ChatLive` |
| Cache | Nutrition mode is part of the LLM cache key | `Mise.Llm` |

The prompt constraint is defense in depth. The output filter is the guarantee.

## The filter contract

```elixir
Nutrition.filter(content, show_nutrition: false)
#=> {:ok, filtered} | {:blocked, reason}
```

- The `:show_nutrition` option is mandatory. A caller that omits it gets a
  `KeyError` rather than a silent pass. Any value other than `true` (including
  `nil` or a string) is treated as hidden, so a stale flag fails closed.
- A `%Mise.Accounts.User{}` (or any map with a `show_nutrition` field) and a
  bare value are accepted.
- `show_nutrition: true` passes content through unchanged.

Reasons are bounded:

| Reason | Meaning |
|---|---|
| `{:denylisted, label}` | Rewritten prose still matched a rule |
| `:empty_after_rewrite` | Nothing safe remained |
| `{:nutrition_field, path}` | A structured value carried a nutrition-shaped key; string keys collapse to `:key` so model text does not cross the boundary |
| `:unsupported_content` | Structs or unknown terms; fail closed |

Callers decide what a block means for their surface: omit a field, ask a
clarifying question, or render a safe fallback. They must never render the
blocked value.

### Prose rewriting

The filter removes offending sentences and lines, rejoins the rest, and scans
again. If anything still matches, the whole content is blocked. A response that
becomes empty is blocked rather than returned blank. This is the
rewrite → block fallback required by spec §4.

### Structured content

Maps and lists are walked recursively. Nutrition-shaped keys (`kcal`,
`calories`, `protein_g`, `carbs_g`, `fat_g`, `sugar_g`, `sodium_mg`, `fiber_g`,
`energy_kj`, `macros`, `macro_targets`, `target_*`, `deficit`, `bmi`, and any
key matching a nutrient stem) block the whole value with the path to the
offending key. They are not silently dropped: a macro bar is nutrition content,
and the caller must choose not to render it. String values inside structured
content are prose-filtered. Structs are blocked; callers pass plain maps.

## Denylist and framing policy

Always blocked:

- calories / kcal, kJ / kilojoules, cal
- macros / macronutrients
- protein, calorie, caloric, macro or nutrition targets / goals / intake
- "hit your protein/macros/calories"
- deficits, caloric deficits
- nutrient grams ("40g of protein", "protein 40g") and percentages
  ("40% protein")
- weight loss / fat loss, "lose weight/fat", "cutting weight/fat/carbs/calories"
- carbs / carbohydrates, "low/high in carbs/protein/fat", "good source of
  protein"
- judgmental framing: "healthier", "unhealthy", "guilt-free", "cheat day/meal",
  "clean eating", "good/bad for you", "earned your meal"

**Not** blocked, because they are legitimate cooking or planning language:

- bare `cut`: "cut the onions"
- bare `bulk`: "bulk cooking is welcome" (a planning tunable)
- bare `protein`: "at least two different proteins a week" (variety, not a
  macro target)
- bare `target`: "set a target of four servings"
- `healthy` without a choice/judgment frame: "a healthy portion of greens"

Framing rules close the gap: "on a cut", "cutting phase", "bulk up", "bulking",
"bulk phase", "caloric surplus" are blocked. The true/false-positive pairs are
covered in `test/mise/nutrition_test.exs`.

## Test coverage

`test/mise/nutrition_test.exs` is the ship gate:

- opted-in content passes unchanged, including macros;
- partner prose with a nutrition sentence is rewritten, not leaked;
- a fully nutrition response is blocked;
- framing true/false positives (`cut onions`, `bulk cooking`, `proteins` pass;
  `on a cut`, `bulk up`, `hit your protein target` block);
- structured nutrition keys block with a path, including nested lists and
  camelCase keys;
- unsupported terms fail closed;
- the missing option raises;
- the prompt constraint contains the full prohibition set;
- a golden-path corpus of week summaries, recipe discovery and general Q&A
  never returns nutrition language for a hidden user, while clean narratives
  pass unchanged.

`test/mise/planning_test.exs` adds the read-time layer: a legacy statement with
arbitrary nutrition language is filtered, and an entirely nutrition statement
renders as an empty string.

`test/mise/planner/*` adds the planner surfaces: the pool's internal audience
allows `core_proteins`/`salt` while the render filter still blocks them; a
partner-facing narrative is rewritten; a blocked or failed narrative falls back
to deterministic portion text; portions are whole numbers and unknown weights
print “weight unknown”.

`test/mise_web/live/plan_live_test.exs` adds the rendered planner page: a hidden
viewer's summary never shows a calories sentence, an opted-in viewer sees it,
and flipping the flag while the page is open clears the rendered summary.

`test/mise_web/live/home_live_test.exs` guards the dashboard overview: hidden
users see no nutrition values or progress bars, opted-in users see macro bars
with accessible target ratios, and an opt-out broadcast clears the block.

`test/mise/llm_test.exs` also verifies bounded prompt history: hidden-user
history drops nutrition sentences and blocked entries, system roles are ignored,
the latest 16 turns are kept and text over 2,000 characters is truncated;
visible-user history passes through. The preference interview collects answers
in socket state and passes them through the same `profile.prefs_draft` LLM
boundary and approval card before anything can be frozen.

`test/mise_web/live/chat_live_test.exs` adds the chat surface: a hidden-nutrition
partner's Q&A answer is rewritten to drop the nutrition sentence, an opted-in
viewer sees the same answer unchanged, and a flag broadcast clears model prose
from the open conversation while typed cards remain.

`test/mise/router/handlers_test.exs` guards the handler boundary: a
nutrition-shaped shopping item name is neutralised for a hidden viewer before a
confirmation card can render it, and left unchanged for an opted-in viewer.

## Offline cache and sign-out

A service worker can outlive a session. If it cached a rendered page, the next
person to unlock the phone could see the previous user's list, plan or a
nutrition-rendered summary. The cache rule is therefore part of the safety
boundary, not a performance detail:

- The worker caches only the static shell: `/offline.html`, the manifest, the
  icons and `/assets/*`. It never writes navigation responses, the shopping
  page, plan pages, chat, or any authenticated HTML to Cache Storage. The
  browser pipeline also sets `Cache-Control: no-store` on HTML responses.
- A cold start offline serves the data-free `/offline.html` shell. Offline
  shopping writes work on a list that is already open; reopening the app offline
  does not reconstruct one user's list for the next user.
- The IndexedDB outbox stores only the typed shopping operation (name, quantity,
  unit, category, notes, checked, UUID, timestamp). It never stores macros,
  targets or nutrition-shaped keys; replay renders nothing and the list reload
  is the normal shopping surface.
- Signing out clears Cache Storage, every `mise-outbox-*` database and any
  `mise:*` local keys before the logout navigation, then asks the worker to
  restore the static, data-free shell. Outbox databases are scoped by user id,
  so an expired session cannot hand a queue to another account.
- `/r/:slug` and `/browse` are public, read-only, and unaffected by the worker's
  navigation rule (network only).

`test/mise_web/pwa_test.exs` asserts the offline shell loads no application
bundle and embeds no user id; `test/mise_web/live/shopping_live_test.exs` runs
the offline replay path without any nutrition field.

## Adding a new surface

1. Build the prompt with `Mise.Llm.propose/2` so the constraint is injected.
   Use `propose_internal/2` only for a payload that can never reach a user.
2. Pass the decoded payload through `Nutrition.filter/2` before constructing
   the user-visible value.
3. If the content is persisted, filter again on read: a flag can change after
   the write.
4. Add a partner-facing golden-path test. A prompt template without one does not
   merge.

## Known limits

- The filter is rule-based. It favors blocking over guessing, so it may remove a
  safe sentence that shares a line with a claim. That is an acceptable failure
  mode.
- Bare `protein` is allowed by design to keep variety statements usable; a
  model that writes "protein is important" without a target or gram figure can
  slip through. The prompt constraint and review process are the backstop for
  that narrow case.
- No filter can validate images or external links. Cookbook-photo import is the
  one image entry point: the vision adapter's returned text passes
  `Schema.validate/2` and `Nutrition.filter/2` before it reaches the review
  screen, and the upload itself is never rendered as nutrition content.
- Chat cards are filtered when composed. A later flag flip clears model prose but
  does not recompose cards already on screen; they hold catalog dish names,
  portions, waste counts and shopping rows, not macros.
- User-typed catalog and list text (a shopping item name, a waste reason) is
  rendered as typed elsewhere in the app. Model-originated strings reach those
  writes only after passing the render filter in `Mise.Llm` (the classifier
  proposal is filtered as a whole), and the chat card neutralises a
  nutrition-shaped name for a hidden viewer.
- `Llm.propose/2` always applies the render filter. Planner pools are fetched
  through `Llm.propose_internal/2`, which marks the proposal `audience:
  :internal` and uses `Nutrition.filter_internal/1`: planning keys such as
  `core_proteins` and `salt` are allowed because the payload is never rendered,
  while nutrition prose in string values is still blocked. The render filter was
  not weakened; a render-audience call on the same payload still blocks. An
  internal proposal must never be rendered directly, user-visible narrative
  goes through `Nutrition.filter/2`.
