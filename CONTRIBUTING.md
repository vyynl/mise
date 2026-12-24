# Contributing

Mise is a self-hosted household app and a portfolio artifact. Contributions
should keep the codebase legible to a stranger and the safety claims testable.

## Setup

- Elixir 1.20 / OTP 29, SQLite 3.
- `mix setup` fetches dependencies, creates the database, and runs migrations.
- Start the app with `mix phx.server` at <http://localhost:4000>.
- Provision the first account:

  ```bash
  mix mise.admin --email you@example.com --name "Your Name"
  ```

  Open the printed single-use setup link on the device that will hold the
  passkey.

`PUBLIC_URL` defaults to `http://localhost:4000` in development. Override it to
test links, OAuth callbacks or cookie behavior:

```bash
PUBLIC_URL=https://mise.example.com mix phx.server
```

## Demo preview

The GitHub Codespaces dev container seeds a disposable demo household and
starts Mise automatically. Locally:

```bash
DEMO_MODE=true mix run priv/repo/demo_seeds.exs
DEMO_MODE=true mix phx.server
```

Click **Explore demo** on `/login`. The demo sign-in is refused unless
`DEMO_MODE=true`; never enable it on a household instance.

## The gate

Every change must pass:

```bash
mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix test && mix mise.docs_check
mix assets.build   # when JS/CSS changed
```

Do not commit on red. Format before committing (`mix format`).

## Pull requests

- Keep a change focused; one concern per PR.
- Add or update tests for behavior changes. Context tests for domain rules,
  LiveView tests for interaction, golden-path tests for safety claims.
- Update the docs and ADR in the same change. A new public module, endpoint,
  policy or deployment assumption without a doc update is incomplete.
- Never commit secrets, `.env`, database files, preview seed scripts, `notes/`,
  `.claude/`, or the agent-facing `AGENTS.md`/`CLAUDE.md`. They are git-ignored
  for a reason.
- Do not commit build output under `priv/static/assets/` or preview uploads
  under `priv/static/uploads/`.
- Screenshots and GIFs belong under `docs/screenshots/` and `docs/media/` only
  when web-optimized and referenced from `README.md` or another shipped doc.
  Refresh them against a local seeded preview and keep the seed out of git.

## Project rules

- Contexts own their tables. Cross-context writes go through an `InternalApi`.
- Every write re-authorizes the actor against the database.
- No LLM writes: model output proposes; typed validators and handlers commit.
- All model output that can reach a user passes `Nutrition.filter/2`; a
  `show_nutrition: false` viewer never sees nutrition data.
- Public `/r/:slug` and `/browse` stay read-only.
- Approval stays gated by `Planner.approve/2` (readiness + waste audit).
- Financial values use `Decimal`/integer cents, never floats.
- Ecto query values are pinned with `^`; no input interpolation.

## Documentation style

Lead with what a thing is and why it exists, then how. Prefer short paragraphs,
tables and diagrams to prose walls. Every significant decision belongs in an
ADR under `docs/ADRs/` with context, decision, alternatives and consequences.
`mix mise.docs_check` verifies required docs, relative links and shipped
`TODO`/`FIXME` markers. Markdown prose style is reviewed by humans in pull
requests rather than enforced by a linter.

## Reporting bugs

For security issues, follow [`SECURITY.md`](SECURITY.md) instead of opening a
public issue. For everything else include the commit, steps to reproduce, the
expected/actual result and the relevant log lines with secrets removed.
