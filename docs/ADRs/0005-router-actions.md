# ADR 0005 — Router and typed action validation

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §2 chooses a hybrid decision model: a deterministic
router first, an LLM fallback only when rules miss, and typed actions validated
before commit. §6 fixes the intent taxonomy and the action shape
(`%{intent, payload, confidence, source, trace_id}`), requires low-confidence
turns to clarify, and requires a bounded turn log. §4 forbids any LLM write path.
The nutrition filter and LLM boundary land in the same wave.

## Decisions

### 1. Stable string IDs, one taxonomy

`Mise.Router.Taxonomy` is the single list of §6 intent IDs. `kind` is a string,
not an atom: IDs are persisted in proposals, prompts and logs, and a string
cannot exhaust the atom table. `qa.general` is the only prose intent; `admin.*`
is UI-only and is rejected by the router.

**Why:** every layer (classifier, validator, prompt registry, turn log) needs the
same vocabulary. A string ID is also serializable without a conversion table.

### 2. Rules first, the model only on a miss

`Mise.Router.Classifier` runs ordered regex rules with named captures, then a
small conversation state (`last_intent`, `pending`). A confident rule is never
overridden by the model. Only a total miss calls
`Llm.propose("router.classify", ...)`.

**Why:** most household messages are a small set of imperatives ("add X", "plan
next week", "we need Z"). Rules are free, deterministic, testable, and explain
themselves. The model is reserved for freeform phrasing and discovery.

**Consequence:** a rule that extracts an incomplete payload (for example "plan"
without a week) is still classified, then clarified by the validator. The
classifier does not guess missing entities.

### 3. `Intent` is classified, `Action` is validated

`%Intent{kind, entities, confidence, source, trace_id}` is what classification
produces. `%Action{intent, payload, confidence, source, trace_id}` is built only
after the validator accepts the payload. A handler receives an `Action` and can
trust its shape — but must still authorize and re-check live state.

**Why:** keeping the two structs separate makes it impossible to hand an
unvalidated model proposal to a handler by accident.

### 4. Validators are changesets with no database access

`Mise.Router.Validator` maps each intent to an Ecto type map and required fields,
casts the proposal, then applies shape rules: positive quantities, an http(s)
URL, a Sunday week start, known weekdays/meals, a non-empty resolution list, bounded
integer ids. Unknown and `admin.*` intents are rejected.

**Why:** changesets give normalization (strings to dates/decimals/ids) and a
stable error shape for clarification. Pure validation is testable without a
database and cannot accidentally mutate state.

Free-form maps (`recipe.edit`/`plan.edit_slot` changes, `recipe.split`
components, `plan.propose` slot overrides, `plan.waste_resolve` resolutions) are
key-allowlisted, so a model proposal cannot smuggle arbitrary keys into a
handler that later trusts them.

**Consequence:** existence checks (does this item/recipe/slot exist?), ownership,
authorization, and the waste-audit gate for `plan.approve` belong to the commit
handler, not the validator. A valid action is "could be executed", not "is
allowed".

### 5. Low confidence clarifies

Action confidence below `config :mise, :router, confidence_threshold` (default
0.7) returns `{:clarify, :low_confidence}` before validation or commit. The
final fallback after a model failure is `qa.general` with confidence 0.4, so an
unavailable model produces a clarification, not a guess.

**Why:** §6 says ambiguous input produces a clarifying turn, not a silent
commit. A deterministic fallback that still "answers" would defeat that rule.

### 6. Commits are injected typed handlers

`Pipeline.handle/2` resolves `ctx[:handlers][intent]` (or `:default`). A handler
returns `{:ok, result}`, `{:clarify, reason}` or `{:error, reason}`. The
production handler map is **empty** in this wave: shopping, planner and slot-update
handlers arrive with their owning contexts. With no handler, the pipeline
clarifies with `:handler_unavailable`.

**Why:** this is the structural guarantee behind "no LLM writes". The LLM can
only produce a proposal; validation can only produce an `Action`; only a named
handler can touch a context, and handlers are injected by the caller that owns
the authorization context. Tests inject a handler to prove the commit path.

**Alternative:** a default dispatcher that writes the obvious actions now.
Rejected: the shopping and planner contexts do not exist yet, and a fake commit
would create the exact bypass the spec forbids.

### 7. Goals are refused for hidden-nutrition users

`profile.goals_set` is refused with `{:clarify, :nutrition_hidden}` when
`show_nutrition` is false, before any model call. Other intents are unaffected.

**Why:** goals are an opt-in capability and a nutrition surface. A hidden user
should not be able to enter a goal flow through chat, even though the planner
would apply targets silently if they already had a profile.

### 8. The turn log is bounded and content-free

`Mise.Router.TurnLog` writes `trace_id`, `intent`, `path` (`rule|llm|fallback`),
`latency_ms`, integer `token_cost_micro_usd`, `cache_hit` and `outcome`
(`commit|clarify|reject|reply`). It stores no message text. After each insert it
keeps the newest `config :mise, :router, turn_log_cap` rows (default 5,000).

**Why:** §6 asks for intent/path/latency/cost observability. Storing the message
would turn a debugging log into a second copy of user content. The cap keeps
SQLite small on a household deployment.

### 9. No chat UI in this wave

The pipeline is exercised by tests and ready for a LiveView, but no chat surface
ships before the nutrition filter and golden-path suite are green. This wave
lands that safety layer first.

## Consequences

- Contexts add handlers with their features; the router does not grow a switch
  statement of writes.
- Every new intent needs a taxonomy entry, a classifier rule (or an explicit
  model-only path), a validator spec, and tests.
- The prompt registry gains a template when an intent needs model assistance;
  each template must carry a nutrition test.
- Turn-log pruning runs inline after inserts; if it becomes noticeable, move it
  to the `maintenance` queue without changing the contract.

## Addendum (ADR 0009)

The production handler map is no longer empty: `Mise.Router.Handlers`
implements the planner and shopping intents (ADR 0009), and every other intent
still clarifies with `:handler_unavailable`.

Two small extensions accompanied that wave, neither changing the outcome
vocabulary:

- `%Mise.Router.Action{}` gained `:result`. A handler's `{:ok, result}` now
  returns `{:commit, %{action | result: result}}` so a surface can render what
  was committed. A commit is still `{:commit, action}`.
- The classifier reads `week_plan_id`, `week_start` and `proposal_pending` from
  conversation state to fill entities only the surface knows (which plan is
  under discussion, whether a confirmation means *apply* or *approve*).
  Validation still decides whether the resulting action is complete.

