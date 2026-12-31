# 0017 — Multi-dish slots and freezer portions

**Context.** A slot held one recipe, pairings were display-only, components
were absent from shopping, and leftovers had no persistent portion inventory.

**Decision.** Add `week_plan_slot_dishes` with per-dish batch sizes and
cooked/freezer source. Lunch/dinner require an entree main; sides/sauces are
companions. Pairing/served_with links drive suggestions; substitute links are
swaps only. Component ingredients expand with scaling and deduping. Add
`freezer_batches` and an approval ledger; solver draft capacity is bounded,
approval deducts once, revocation returns future unconsumed portions, and
shopping skips freezer dishes while keeping fresh sides. Frying oil uses an
absorbed fraction for macros only. Saving/approval/edits route through typed
context APIs.
