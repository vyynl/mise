# Security

Mise is designed for a private household on a self-hosted host. The operator
owns the network, TLS and the data volume; this document states what the app
does and does not protect.

## Reporting

Please use GitHub's **private vulnerability reporting** ("Report a
vulnerability" on the repository's Security tab) rather than a public issue.
Include the affected version, a reproduction, and any suggested fix. Do not
include real household data, credentials or production logs. We aim to
acknowledge within a week and to publish a fix and advisory once a patch is
available. Please allow time for a release before public disclosure.

## Supported versions

Security fixes land on `main`; there are no maintained release branches yet.
Run a current image and keep dependencies patched. Hex prints known advisories
during `mix deps.get`, and the project takes those seriously (for example, the
Phoenix/LiveView/db_connection advisories current at the time of writing are
resolved in the pinned versions).

## Threat model

**Trusted:** household members with an account; the host and its volume.
**Untrusted:** unauthenticated visitors; recipe pages and JSON-LD fetched from
the public internet; barcode data; model output; pasted recipe URLs.

The app assumes one household and one node. It is not a multi-tenant service and
does not attempt to isolate households from each other.

## Controls

| Area | Control |
|---|---|
| Accounts | Admin-only provisioning, no self-registration; discoverable passkeys and TOTP; opaque session tokens hashed at rest; session renewal on login; logout deletes the token. |
| Authorization | Every LiveView/controller write re-authorizes against the database; a revoked session writes nothing. |
| CSRF | `protect_from_forgery` plus CSRF tokens on HTML forms; the LiveView socket is same-origin checked. |
| Public surface | `/`, `/recipes`, `/cookbooks`, `/cookbooks/:slug`, `/r/:slug` and `/browse` are read-only, GET-only public pages regardless of cookies; `/r/:slug`, `/browse` and the public listings are rate limited per client. |
| Input | Ecto changesets and typed action validators; pinned query values; no `String.to_atom/1` on request input. |
| SSRF | Recipe import resolves only public HTTP(S) hosts and re-checks every redirect hop (DNS rebinding after resolution remains a network-policy concern). |
| LLM | Only the router/LLM context calls the provider; output is schema-constrained; model output never writes the database; rendered output passes `Nutrition.filter/2`. |
| Secrets | Environment variables only; `.env`, keys and databases are git-ignored; Gitleaks runs in CI. |
| HTML caching | Authenticated HTML is never cached by the service worker; HTML responses are `Cache-Control: no-store`; sign-out clears Cache Storage and the offline outbox. |
| Offline writes | Typed replay boundary with per-operation re-authorization; no ad-hoc SQL write path. |
| Demo mode | `DEMO_MODE=true` is off by default; `POST /demo` returns 404 unless enabled, shares the auth rate limit, and signs in only the seeded non-admin demo member. Use it only with a disposable database. |

## Operator responsibilities

- **TLS and exposure.** The image serves HTTP. Put it behind a reverse proxy or
  tunnel, or keep it on a trusted network. Mise sends
  `Strict-Transport-Security` when `PUBLIC_URL` is `https://`, but does not
  redirect HTTP→HTTPS; add the redirect at the proxy if you need it. Set
  `PUBLIC_URL` to the external scheme/host so cookies and WebAuthn behave.
- **Backups.** Snapshots contain the full household database (including TOTP
  secrets and session hashes) and are written `0600`. Protect the `/data`
  volume, encrypt backups if they leave the host, and copy them somewhere
  durable. Restore only while the app is stopped.
- **Network trust.** A LAN deployment over plain HTTP cannot use passkeys
  (WebAuthn requires a secure context); TOTP remains available. Do not expose
  the app directly to the internet without TLS.
- **Host access.** Anyone who can read the SQLite file or a backup can read all
  household data. Database access is game over; disk encryption and volume
  permissions are your controls.
- **Dependencies.** Rebuild regularly and review the advisories Hex prints.
- **Logs.** Do not paste full logs publicly; they can contain request paths and
  timing but not session tokens or passwords by design.

## Data handling

- The database is unencrypted SQLite at rest. There is no application-level
  encryption for TOTP secrets or planning data.
- LLM requests send the relevant prompt context to the configured provider
  (DeepSeek by default for prose/planner; the configured `DECISION_MODEL_BASE_URL`
  decision endpoint, OpenRouter/Perplexity Decider by default, for chat intent
  and recipe tagging when `DECISION_MODEL_API_KEY` is set). The app caches
  responses; it does not send nutrition
  data for a hidden-nutrition user (`Nutrition.filter/2` and the prompt
  constraint enforce that boundary).
- There is no analytics or telemetry phone-home. Turn logs are content-free and
  pruned.
- Recipe imports and barcode lookups contact third-party APIs; their URLs are
  configurable.

## Known limitations

- Sessions are cookie-based; a stolen cookie is a valid session until logout or
  expiry.
- Setup links are bearer tokens valid for 24 hours; they are printed to the
  operator's console and should not be shared or logged elsewhere. Issuing a new
  link does not revoke older unexpired links.
- Rate limiting uses the socket peer address. Behind a reverse proxy every
  client shares the proxy address; enforce per-client limits at that proxy if it
  matters. A forged `CF-Connecting-IP`/`X-Forwarded-For` header cannot bypass
  the app's bucket.
- CI runs `mix hex.audit`, `mix deps.audit`, `mix sobelow --skip --exit medium`
  and `mix test --cover`. Sobelow's reviewed skips live in `.sobelow-skips`:
  `Config.HTTPS` is deliberate (TLS is the operator's reverse proxy, ADR 0013),
  `Misc.BinToTerm` is the `:erlang.binary_to_term(..., [:safe])` passkey decode,
  and `XSS.SendResp` is the static public-recipe 404 document. Re-audit those
  entries if the surrounding code changes.
