# Nutrition safety

Mise is not a nutrition app for people who have not opted in. A user with
`show_nutrition: false` must never see calories, macros, targets, deficits, or
judgmental food language — in the UI, in stored text, or in anything a model
writes (`mise-spec.md` §1, §4, §7 item 9). This document describes how that
claim is enforced and how it is tested.

## The hard constraint

1. Nutrition display is opt-in per user. `users.show_nutrition` defaults to
   `false`.
2. The flag gates **rendering only**. An opted-in user keeps macro-aware plans
   without seeing numbers, because the planner reads targets silently through
   `Planning.macro_targets/1`.
3. Every model output that can reach a hidden-nutrition user passes through
   `Mise.Nutrition.filter/2`, even when the prompt already carried a constraint.
4. A filter result is binary: safe content or a block. There is no "almost
   safe" path.

## Enforcement layers

| Layer | Mechanism | Where |
|---|---|---|
| Prompt | Strict constraint injected into every LLM system prompt for hidden users | `Nutrition.prompt_constraint/0` consumed by `Mise.Llm.propose/2` |
| Output filter | Prose rewrite → re-scan → block; structured nutrition keys block | `Mise.Nutrition.filter/2` |
| Structured reads | Stored statement text is filtered on every read, not only on compose | `Planning.renderable_statement/2` |
| Prompt inputs | Model prompts read `Planning.InternalApi.current_statement_text/1`, never the raw statement struct | `Planning.InternalApi` |
| UI | Goal/metrics blocks are absent; goal fields are ignored server-side; values are not placed in assigns | `PlanningLive` and the planning templates |
| Live updates | A flag change broadcasts on `planning:user:<id>` so idle sockets drop goal content | `Planning` + `PlanningLive` |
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

- bare `cut` — "cut the onions"
- bare `bulk` — "bulk cooking is welcome" (a planning tunable)
- bare `protein` — "at least two different proteins a week" (variety, not a
  macro target)
- bare `target` — "set a target of four servings"
- `healthy` without a choice/judgment frame — "a healthy portion of greens"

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

## Adding a new surface

1. Build the prompt with `Mise.Llm.propose/2` so the constraint is injected.
2. Pass the decoded payload through `Nutrition.filter/2` before constructing
   the user-visible value.
3. If the content is persisted, filter again on read — a flag can change after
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
- No filter can validate images or external links; those surfaces must not be
  used to render nutrition content.
- `Llm.propose/2` filters every payload, including future internal planner
  pools. A pool that names `core_proteins` or `salt` can be blocked for a hidden
  user. The planner wave must either pass only the user-visible payload through
  `Nutrition.filter/2` or add a separate internal-payload validation path; do
  not weaken the render filter.
