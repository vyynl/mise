# 0018 — Perplexity Decider via OpenRouter

**Context.** Chat intent classification and recipe tagging are bounded routing/
labelling decisions, not prose generation. The owner prefers Perplexity Decider
(Flash or normal) over a separate Jev connection.

**Decision.** Add a separate `:decider` connection using the Decisions API shape
and `Mise.Llm.Decisions`. Configure it like the main LLM with
`DECISION_MODEL_API_KEY`, `DECISION_MODEL_BASE_URL`, `DECISION_MODEL_MODEL` and
`DECISION_MODEL_TIMEOUT_MS`; defaults point at OpenRouter
(`https://openrouter.ai/api/v1`) and `perplexity/pplx-decider-v1.2` (stable
routing/tagging default). Set
`DECISION_MODEL_MODEL=~perplexity/pplx-decider-flash-latest` for Flash (or
point the base URL at another compatible endpoint). The default uses stable
v1.2 rather than v1.3 because v1.3 is currently on a short-term promo.
`router.classify` and `recipe.tag` map existing schemas to typed Decisions
questions (`choice`, `score`, `noul`, `extract_text`) and back. When the
decider is configured it classifies every chat turn first; the deterministic
rule classifier is the fallback when no key/adapter is loaded, or when the
decider times out, errors, blocks or returns unusable output. Low-confidence
answers clarify rather than committing, never a silent write. Each classifier
call receives the conversation state (`last_intent`, `pending`,
`proposal_pending`) and recent user/assistant history, so short follow-ups like
"yep, that works" resolve against the previous question or pending action; a
clarification persists a pending action for the next turn. `mix mise.decider.eval`
compares candidate models against real messages and recipes before changing the
default.

**Consequences.** No free-form model text is trusted; decisions stay cacheable
and schema-validated; core flows work with no AI key.
