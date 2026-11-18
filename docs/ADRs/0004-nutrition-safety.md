# ADR 0004 — Nutrition safety as a shared filter

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §1 makes "no shame, no surprise nutrition" a guiding
principle, §4 makes it a hard constraint on chat, §7 item 9 makes a tested
filter a ship gate, and §8 assigns it a cross-cutting contract: any context that
would emit nutrition passes through `Nutrition.filter/2`. The planning wave
already filters stored preference statements on read, but there was no shared
filter and no chat surface yet.

## Decisions

### 1. One entry point with a mandatory flag

`Mise.Nutrition.filter/2` accepts prose, maps and lists. The nutrition-display
flag is a required option (`Keyword.fetch!/2`); missing it raises. A user-shaped
map or a bare boolean is accepted for ergonomics.

**Why:** the dangerous mistake is forgetting the flag, not passing the wrong
type. Failing loudly means a new caller cannot silently bypass the boundary.

**Alternative:** `filter/1` for opted-in users and `filter_hidden/1` for
everyone else. Rejected: two names invite calling the wrong one, and the flag is
usually already in hand.

### 2. Rewrite, re-scan, then block

Prose is split into sentences/lines, offending units are removed, and the result
is scanned again. A residual match or an empty result is a block.

**Why:** removing one sentence usually preserves a useful answer, while a
residual match means the removal was not safe. A blank response is not a safe
answer to a user who asked a question.

**Alternative:** replace denylisted terms with placeholders. Rejected: a
placeholder still draws attention to the removed nutrition content, and partial
rewrites can leave grammatical or semantic fragments that imply the number.

### 3. Structured nutrition keys block, they do not disappear

A map/list containing `kcal`, `protein_g`, `macros`, `target_*`, `deficit`,
`bmi` and similar keys returns `{:blocked, {:nutrition_field, path}}`.

**Why:** a macro bar is nutrition content even when every string value is clean.
Silently dropping the field would make the caller believe it rendered a complete
object and hide the fact that the model produced forbidden data.

**Alternative:** strip the keys and return the rest. Rejected for the same
reason: it makes leakage a silent data-loss bug instead of a visible block.

### 4. Framing-aware denylist

Calorie/macro/deficit/target language is always blocked. Bare `cut`, `bulk`,
`protein`, `target` and `healthy` are not; phrases such as "on a cut",
"bulk up", "hit your protein target" and "healthier choice" are.

**Why:** a naive word list blocks "cut the onions" and "bulk cooking is
welcome", which are core cooking and planning language. A filter that breaks
normal instructions will be weakened or bypassed. Framing rules keep the guard
usable.

**Consequence:** the denylist is a policy list, not a proof. The true/false
positive pairs are tests, and every new rule must add both.

### 5. The prompt constraint lives beside the filter

`Nutrition.prompt_constraint/0` is the canonical system text injected for hidden
users. The LLM layer calls it; it does not own a copy.

**Why:** prompt and output rules drift when they live in different modules. One
owner makes "add a new prohibited term" a single change with one test surface.

### 6. Storage is not a gate

`Planning.renderable_statement/2` keeps the precise legacy-clause strip as a
pre-pass and then calls `Nutrition.filter/2` on every read. A block renders as
an empty string.

**Why:** an approved statement is frozen text. A flag can change after approval,
and rows written by earlier versions cannot be fixed at compose time. The read
path is the only place that sees the current flag.

## Consequences

- Every future prompt template must call `Llm.propose/2` and every renderer must
  call `Nutrition.filter/2`; review treats a missing call as a P1.
- The golden-path suite is the ship gate for spec §7 item 9.
- The filter can over-remove a safe sentence that shares a line with a claim.
  This is preferred to leaking and is documented for reviewers.
- The planner can keep using macro targets silently; only the narrative/render
  path is filtered.
