# 0016 — Recipe tags, USDA name prefill and unknown nutrition

**Context.** Imported recipes carried only cuisine, role, meal booleans and
times; imported ingredient stubs had no purchase defaults or nutrition.

**Decision.** Add `main_protein`, `skill_level`, `manual_tags` and
`meal_tag_default_version` to recipes. Deterministic `Recipes.Tagging` fills
missing tags; the decider can enrich them through `apply_auto_tags/2`, which
never overwrites fields in `manual_tags`. New entrees/sides/sauces default to
dinner only; old lunch defaults go to `/recipes/meal-tags` for explicit bulk
review. Import defaults prefer count, then spice volume, then grams. USDA FDC
name search prefills pending stubs while keeping `source: :generic_pending_review`.
Incomplete nutrition stays `unknown`, never zero.

**Consequences.** Existing rows keep their tags until reviewed; manual edits are
durable; missing data is visible instead of hidden as zero.
