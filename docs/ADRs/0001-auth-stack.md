# ADR 0001: Authentication stack

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §2 lists `ash_authentication` *or* Pow + `wax` as
defaults, and explicitly allows an override with justification. The baseline is
Phoenix 1.8.17 / LiveView / Ecto / SQLite with no Ash resources.

## Requirements

- Multiple passkeys per user, using **discoverable WebAuthn credentials**
  (hardware keys and synced passkeys).
- **TOTP** as the alternate second factor.
- Optional **GitHub / Google OAuth** per user.
- **Admin-only user creation**, no self-registration.
- Plain Ecto changesets are the typed-action validators everywhere else in the
  spec (§2 decision model, §6 validation pipeline).

## Decision

Use a small, explicit **Ecto-native auth stack**:

| Concern | Library |
|---|---|
| WebAuthn registration / assertion | `wax_` 0.7 (the FIDO2 library; the `wax` Hex name is an unrelated WhatsApp client) |
| TOTP | `nimble_totp` |
| OAuth | `assent` (GitHub + Google strategies) |
| Sessions | Phoenix signed cookie + hashed opaque tokens (`user_tokens`) |
| Password hashing | none: there are no passwords |

`Mise.Accounts` owns all auth tables and exposes session, passkey, TOTP and
identity operations. A passkey is the primary factor; TOTP is the second factor
for OAuth logins and the recovery sign-in path (`email + code`).

## Alternatives considered

### `ash_authentication`

- Pulls in Ash and an Ash data layer (`AshSqlite` for this project). That would
  convert the domain from Ecto changesets to Ash resources, contradicting §2's
  validator model and §8's typed-action contract for every other subsystem.
- Latest line is 5.0.0-rc (Nov 2026); adopting a release candidate for the only
  door into the app is a poor risk trade.
- It still does not ship WebAuthn or TOTP strategies, so the two hard
  requirements would be hand-written regardless; while the framework cost
  applies to the whole codebase.

### Pow + `wax`

- Pow 1.0.39 (and `main` as of this writing) declares
  `{:phoenix, ">= 1.3.0 and < 1.8.0"}`. The baseline is Phoenix 1.8.17, so Pow
  cannot be installed without downgrading Phoenix, a worse trade than writing
  the small session layer.
- Pow's value is its password/registration controllers, which the spec
  explicitly forbids (admin-only creation, no self-registration). Its session
  plug also expects credential authentication, while Mise's primary factor is a
  passkey.
- `wax` itself is retained from this option (as the `wax_` package).

## Consequences

- No new framework; the domain stays plain Ecto. Auth is auditable in
  `lib/mise/accounts.ex` and `lib/mise/accounts/webauthn.ex`.
- Sessions are opaque 256-bit tokens stored as SHA-256 hashes; the cookie is
  signed, `SameSite=Lax`, `Secure` when `PUBLIC_URL` is HTTPS, with a 60-day
  lifetime. Login renews the session id; logout deletes the hash server-side.
- The WebAuthn origin is `PUBLIC_URL` and the RP ID is derived from it
  (`:auto`). They must match the browser origin or every ceremony fails; see
  [ADR 0013](0013-deployment.md).
- Passkey options are prefetched on page load (refreshed on focus when stale) so
  `navigator.credentials.create/get` is invoked directly in the click/tap task.
  This preserves user activation on iOS Safari and avoids empty
  `allowCredentials` compatibility issues during discoverable sign-in.
- OAuth redirect URIs also derive from `PUBLIC_URL` (`/auth/<provider>/callback`).
- TOTP secrets are stored as raw bytes in the database. A database dump
  therefore contains the second factor; access to the database is already
  game-over, but at-rest encryption is a follow-up if the threat model changes.
- OAuth identities never create users. If an identity is not linked, sign-in is
  refused; a signed-in user can link providers from the security page.
- The first administrator is provisioned out of band
  (`MISE_ADMIN_EMAIL` during `mix ecto.setup`, or `mix mise.admin`).
