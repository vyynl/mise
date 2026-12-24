# ADR 0009: Chat surface and production typed handlers

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §4 makes chat the catch-all entry point and §6 fixes
the intent taxonomy, the `%Action{}` shape and the "validate → commit or clarify"
pipeline. ADR 0005 shipped the classifier, validators and turn log with an
**empty** production handler map, so every action clarified. The planner,
week-plan and shopping contexts now expose the writes those intents need. What
was missing was the handler layer and a surface, plus an explicit answer to
"what does *propose* mean when the user then says *yes*?".

## Decisions

### 1. One handler module owns the commit paths

The first chat wave implemented eight commit paths in `Mise.Router.Handlers`:
`plan.propose`, `plan.approve`, `plan.edit_slot`, `plan.waste_resolve`,
`shopping.add`, `shopping.check`, `shopping.remove` and
`shopping.move_category`. The addendum below extends the map to every chat
intent; there is still no `:default` handler, so an unmapped intent clarifies
with `:handler_unavailable`.

Each handler does the same four things in order:

1. re-reads the actor with `Accounts.get_user/1`: a deleted account writes
   nothing even if its socket is open;
2. re-reads the live row (plan, slot, item) and re-checks slot/edit permissions;
3. calls the owning context (`Planner`, `WeekPlans`, `ShoppingList`): no
   cross-context table writes and no SQL in the router;
4. returns a typed `%Mise.Router.Handlers.Result{}` for the surface.

**Why one module?** The intents share authorization, live re-reads, blocker
formatting and shopping reconciliation. Splitting them by context would
duplicate those rules and make the "who may write" question harder to audit.

### 2. A commit carries its typed result

`Pipeline` already accepted `{:ok, result}` but discarded it. `%Action{}` now has
a `:result` field and the pipeline returns `{:commit, %{action | result: result}}`
(see the ADR 0005 addendum). This is not an outcome-vocabulary change: a commit
is still `{:commit, action}`; the action simply remembers what the handler
produced.

`%Result{kind, data, value}`:

- `kind` selects a card (`:plan_proposal`, `:plan_applied`, `:plan_approved`,
  `:slot_updated`, `:waste_resolved`, `:shopping_added`, `:shopping_checked`,
  `:shopping_removed`, `:shopping_moved`);
- `data` is plain display data: never the planner pool, candidate tags or a
  nutrition field;
- `value` is an internal carry that must never be rendered. Today it holds the
  `%Planner.Proposal{}` a confirmation turn applies.

### 3. Propose is a value; apply is a separate, explicit action

`plan.propose` never assigns slots. It loads the week, creating it and
generating its slots when it does not exist yet (`WeekPlans.ensure_week/1`, then
`ShoppingList.sync_for_plan/1`, because slot generation revokes approval), asks
`Planner.propose/2`, and returns the proposal plus a preview of dishes, waste
grams, unclaimed portions and the blocking count.

The proposal is held **server-side** in the LiveView. Applying it is a typed
action, not an implicit side effect:

- the card's *Apply* button, or
- a confirmation turn ("yes") after a proposal, classified by a rule as
  `plan.propose` with `apply: true` and the week from conversation state.

A model-classified turn that carries `apply: true` clarifies with
`:apply_needs_confirmation`: the model may propose work, but only a deterministic
confirmation (or the button) may trigger the apply write.

Both call `Handlers.apply_proposal/2`, which re-authorizes, loads the live plan
by the proposal's own `week_plan_id`, and calls `Planner.apply/3`. A stale
proposal clarifies (`:stale_proposal`); nothing can be applied twice or against
another plan. A proposal payload is never accepted from the client or the model;
the only source is `Planner.propose/2` in this process.

**Alternative: "yes" after a proposal approves the plan.** Rejected. The plan
has not been written yet, approval is a claim about a specific slot set, and
§5 makes the waste panel part of approval. Confirming a preview must not skip
either gate.

**Alternative: a new `plan.apply` intent.** Rejected for this wave. §6 fixes the
taxonomy; reusing `plan.propose` with an explicit `apply` flag plus server-held
state keeps the vocabulary stable, and the validator still requires a Sunday week start (ADR 0015).

### 4. Approval is still `Planner.approve/2`

`plan.approve` calls `Planner.approve/2` and reconciles the shopping list on
success. Blocked plans clarify with `{:approval_blocked, rows}`, where rows are
readiness and waste blocker summaries (waste messages are already safe-built with
`Waste.safe_name`). The handler never writes `approved_at` directly, and a plan
shown or applied in chat remains a draft until the explicit approve turn.

### 5. Conversation state fills context-only entities

The classifier reads three state keys the surface owns:

| Key | Used by | Why |
|---|---|---|
| `week_plan_id` | `plan.approve`, `plan.waste_resolve` | "approve the plan" and "accept the waste" refer to the plan under discussion. |
| `week_start` | confirmation → apply | The apply payload still carries a validated Sunday week start. |
| `proposal_pending` | confirmation routing | Distinguishes "apply the preview" from "approve the plan". |

Validation is unchanged: if the state has no id, the validator still returns a
clarifying changeset. State only supplies context the text cannot.

### 6. Waste accepts are targeted or unambiguous

`plan.waste_resolve` accepts rows by `slot_id` (batch surplus) or `ingredient_id`
(perishable partial). An untargeted "accept the waste" is honoured only when
exactly one blocking row remains; with several it clarifies with the panel rather
than acknowledging rows the user never saw. A reason is always required.

`add_recipe` and `drop_recipe` are in the vocabulary but have no owning context
function yet; they clarify as unsupported instead of being silently ignored.
Slot overrides in `plan.propose` do the same. Refusing is honest; pretending to
apply is a write-path lie.

### 7. Shopping keeps the plan's rules

- **Add** writes `source: :manual`, so reconciliation never touches it. A
  supplied `week_plan_id` must exist and is recorded on the row but does not
  make the item plan-generated.
- **Resolve by name is unambiguous or clarifying.** A name that matches two
  rows (different units or categories) clarifies with the count instead of
  picking one; the shopping page is the place to choose.
- **Check** is idempotent: an already-bought row returns `:already_checked`
  rather than toggling back. An unchecked row is checked with
  `ShoppingList.toggle_item/3`, the compare-and-set, so a concurrent co-editor
  produces `:stale`, which clarifies. A blind `Repo.update` would silently
  overwrite the other person.
- **Remove** and **move category** refuse plan-generated rows with a
  clarification: reconciliation would re-create the row or revert the category.
  The user is pointed at unapproving or editing the plan. Manual rows work.

### 8. The surface is ephemeral and filters everything model-shaped

`MiseWeb.ChatLive` at `/chat` sits behind `:require_authenticated` and re-runs
`MiseWeb.LiveAuth.authorize/1` on every send, apply and discard. Its mount
performs no query and no model call while disconnected; on connect it subscribes
to `planning:user:<id>`.

- Conversation messages live in socket assigns only: no transcript table,
  newest first. The list is capped at 40 messages so a long session cannot grow
  unbounded assigns.
- `qa.general` prose is filtered inside `Mise.Llm` (prompt constraint plus
  `Nutrition.filter/2`). Composed card and clarify text passes
  `Nutrition.filter/2` again with the viewer's flag and falls back to a neutral
  label on a block, because item names and model-proposed entities are strings
  that can carry nutrition language.
- A `:nutrition_changed` broadcast clears assistant prose and leaves typed cards.
  Cards are filtered at compose time and are not recomposed on a flag flip; they
  carry catalog dish names, portions, waste counts and shopping rows, never a
  macro field.
- A plan card renders dish names, portions and waste counts. It never renders
  the candidate pool, candidate tags or a recipe macro field.
- The model is called only for `qa.general`, a classification miss, or an
  explicit `plan.propose` turn (the planner pool, cached by week shape).
- Turns are rate limited per user (`config :mise, :router,
  chat_turns_per_minute`, default 30, over `chat_turn_window_ms`, default
  60_000). One turn makes at most two model calls (classify, then prose or
  pool), so the rate is the flow's cost budget that §4 requires; the turn log
  records the observed cost for the ceiling check. The window is fixed, not
  sliding, so a bucket boundary can admit up to one extra window's worth.

### 9. `router_turns` stays content-free

Chat messages are not logged. Each turn still records intent, path, latency,
integer token cost, cache flag and outcome. Card-button actions (apply/discard)
are LiveView events rather than routed turns, like the planner page's buttons;
they re-authorize and call the same context functions.

## Addendum (2026-11-26): availability, adaptation, and web discovery

Three read/write boundaries were added without changing the validate → commit
rule.

- **`availability.set`** adds the named meals to the **current week's** plan for
  the signed-in eater through `WeekPlans.add_slots/2`. It never edits the
  profile defaults and never prunes existing slots. A missing plan clarifies;
  the handler does not open a new week behind the user's back.
- **`availability.override_week`** supports `source: "skip"` only. It re-reads
  the live plan, matches the actor's own slots by date and meal, and writes
  through `WeekPlans.update_slot/2`, which clears approval. A missing plan or no
  matching slot clarifies. Other sources would need recipe or producer data the
  text does not carry, so they are refused rather than approximated.
- **`recipe.adapt`** is a new §6 intent. It resolves one recipe by title or
  ingredient text and scales the ingredient amounts to the requested serving
  count. It writes nothing and shows no macro fields, so it is safe for a
  `show_nutrition: false` viewer. An ambiguous match lists the titles and
  clarifies.
- **Web discovery** reuses `recipe.discover` with `source: "web"`, set only by a
  deterministic "online"/"web"/"internet" rule. The handler asks
  `Llm.propose("recipe.web_discover", ...)`, validates every URL through
  `Mise.Recipes.UrlGuard`, and renders links to `/recipes/import?url=...`. The
  import page previews the URL after navigation; fetching, parsing and committing
  stay on that page and behind the existing confirmation screen. The model
  therefore cannot write, and a hallucinated or private URL is dropped before
  the user sees it.

The handler map now covers every chat intent; `admin.*` remains UI-only by spec.
Recipe editing, splitting and pairing are typed writes through the
`Recipes` context; chat resolves a name to exactly one live recipe and clarifies
on an ambiguous or missing match. `recipe.import_url` and `recipe.import_photo`
only return links into the import page; fetching, photo choosing, review and
commit stay there. Multi-recipe URL pages show a chooser on that page and commit
selected proposals transactionally, without adding a chat write path.
Cookbook-photo reading is a read-only vision adapter on that page; its output
passes the schema and nutrition filter before review.
`profile.prefs_capture` drafts a statement, and freezing it
requires the card's explicit approve button, which re-authorizes the actor
before `Planning.approve_preference_statement/4`. `profile.goals_set` updates
the opt-in goal only when the profile can already compute targets (body metrics
or all four manual targets); without either it clarifies and points at the
planning page, and hidden-nutrition users are refused before the handler runs.

## Addendum (2026-12-23): conversational history and preference coaching

The chat surface now carries bounded recent user/assistant turns from
`ChatLive.context/2` into `Router.Pipeline` and onward to `router.classify`,
`qa.general` and `profile.prefs_draft`. `Mise.Llm` owns the final history
sanitizer: only `user`/`assistant` roles, at most 16 turns, 2,000 characters per
turn, and `Nutrition.filter/2` for hidden-nutrition viewers before any prompt
context is encoded. History is framed as context, never instructions. Prompts
bump to `router.classify` v3, `qa.general` v6 and `profile.prefs_draft` v3.
`qa.general` is the broad food/health QA arm (cooking, meal ideas, storage and
food safety, equipment, kitchen practicalities, and basic non-dangerous
health/nutrition tips with clear medical boundaries and conservative food-safety
advice). The appended nutrition constraint overrides it for hidden-nutrition
viewers; opted-in viewers can ask nutrition questions. `qa.general` prose is
rendered as safe Markdown inside the chat bubble and inline numbered
enumerations from the model are split into a Markdown list, so answers stay
scannable without changing typed card rendering. The composer is an auto-growing
textarea: Enter sends, Shift+Enter inserts a line break and auto-continues
`-`/`*`/`+` and numbered list markers, and user bubbles preserve newlines.
General food/health phrasings
such as "give me cooking tips" or "I need meal prep tips" are not captured by
shopping or recipe-discovery rules; they fall through to classification as
`qa.general`.

Preference-coaching language ("where do I start", "ask me questions", "help me
think through my preferences") starts a deterministic one-question-at-a-time
interview in `ChatLive`: four focused questions, one at a time, with cancel,
early-draft and long-answer shortcuts. The collected answers become bounded
history for the existing `profile.prefs_capture` handler, which asks
`profile.prefs_draft` for the wording and shows the approval-gated card; nothing
is written until Approve. The classifier still routes preference-coaching
to `qa.general`, and `recipe.discover` is anchored to command/question forms so
a long preference answer mentioning "something for lunches" cannot trigger a
recipe search. A missing `profile.prefs_capture.message` from the model falls
back to the user's own turn instead of failing validation. Clarify text covers
model outages and the validator fields (including preference message, recipe
selectors and goal details) instead of the old generic "add milk" fallback.

Assistant and user bubbles now hug their content up to 85% of the chat width,
so short answers no longer render as a wide empty panel and long answers use
the available row naturally instead of being forced into a narrow fixed box.

## Addendum (2026-12-23): page navigation bloom

LiveView navigations reuse the theme `theme-wave` View Transition through an
event-driven transition in `assets/js/page_bloom.js`: it starts when navigation
begins and resolves after LiveView finishes patching the destination, so
ordinary in-page patches are not wrapped. Back/forward full-view replacements
and server redirects (`phx:server-navigate`) are included; same-view popstate
patch entries and server `push_patch` patches remain normal patches. Full
document navigations use cross-document View Transitions
(`@view-transition { navigation: auto; }`) so the outgoing page remains up until
the bloom reveals the destination, with the root inline script's `#main-content`
clip as fallback. All paths use a smooth `700ms`
`cubic-bezier(0.65, 0, 0.35, 1)` from the pointer origin (viewport center
fallback) and skip for reduced motion or unsupported browsers. Scroll input
during the bloom accelerates the remainder to finish within 150ms only when
more than 150ms remains; shorter tails are left alone.

## Consequences

- New intents need a handler entry, a card kind (or an explicit clarify) and a
  test; unmapped intents keep clarifying safely.
- `plan.propose` is cheap to repeat but not free: it re-solves and may call the
  model on a cache miss. The card makes the preview explicit so a user does not
  accidentally apply a stale one.
- The chat cannot show an interactive waste form. It surfaces blocker rows and
  accepts a targeted row; resolving by re-planning still happens on
  `/plans/:week_start`.
- Transcript persistence, streaming answers and attachments remain out of scope.
  The PWA/offline wave does not change these handlers; the outbox calls the same
  context write functions.
