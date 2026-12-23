# ADR 0010: Offline shopping writes: outbox replay through a typed boundary

**Status:** Accepted (2026-11-25)
**Amends:** `mise-spec.md` §2; the service-worker cache is the static shell only,
not "app shell + last-known lists/recipes". Caching signed-in HTML would outlive
logout and could show one partner's list or a nutrition-rendered summary to the
next user of the device.
**Context:** `mise-spec.md` §2 requires an IndexedDB outbox with client-generated
UUIDs, idempotent replay, last-write-wins per item field, and a LiveView resync
on reconnect. §3 gives every shopping item a client-generatable UUID; §7 item 7
makes the service worker and outbox a ship gate. ADR 0008 deferred the handler
but reserved the identifier. This ADR records how replay, conflict resolution
and caching actually work.

## Decisions

### 1. One typed replay boundary in the owning context

`Mise.ShoppingList.Replay` is a validated operation value:

```elixir
%Replay{
  op: :add | :check | :update | :delete,
  uuid: "client-generated shopping item UUID",
  fields: %{"name" => "oat milk", ...},
  client_ts: "2026-11-25T10:00:00.000Z"
}
```

`Replay.new/1` casts an untrusted map through an `Ecto.Changeset`. The op
vocabulary is an allowlist, not `String.to_atom/1`; the UUID is format-checked;
each op accepts only its own field names, so a client cannot inject `source`,
`week_plan_id`, `key` or `checked_by_id`. `client_ts` is validated ISO-8601
metadata, not a trusted clock.

`ShoppingList.replay_operation/2` and `replay_batch/2` are the only replay entry
points. Every operation calls `Accounts.get_user/1` before touching a row, so a
socket that survives logout or user deletion writes nothing. The LiveView event
`replay_outbox` re-authorizes through `MiseWeb.LiveAuth` and calls the context;
there is no controller, JSON endpoint, or ad-hoc SQL write path.

**Why a context boundary rather than a controller?** The replay rules are the
same rules the live list uses: plan rows are check-only, every write is
authorized, and a committed batch broadcasts. A controller would duplicate them
or bypass them.

### 2. The UUID is the replay identity

The outbox is keyed by `shopping_items.uuid`, never by the integer id or the
name. `get_item_by_uuid/1` reuses the existing unique index; no migration was
needed. Manual items have always received a UUID, and manual names are not
unique, which is why name matching is not an option.

A replayed `add` inserts with the client UUID. If the UUID already exists, the
operation is `:unchanged` and returns the existing row; a unique-index race is
resolved the same way. Replaying a batch twice therefore converges on one row.

### 3. Two conflict rules, deliberately different

| Path | Rule | Failure mode |
|---|---|---|
| Live checkbox (`toggle_item/3`) | Compare-and-set on `(id, checked)` | `{:error, :stale}`; the LiveView reverts and reloads |
| Offline replay `check` | Explicit desired state, last-write-wins per field, arrival order | none; the last replayed value wins |
| Offline replay `update` | Last-write-wins for each supplied field | none; fields not supplied are untouched |

The replay `check` is **not** a toggle and does **not** call `toggle_item/3`.
A toggle is not idempotent: replaying it after a dropped reply would flip the
row twice. The outbox records the state the user chose (`checked: true/false`).

We did not retry the live CAS once and then fall back to last-write-wins. A
`:stale` result cannot distinguish "a partner changed this" from "the row is
gone", and a retry loop would make a two-person list converge on whichever
client reconnects last anyway. Instead, replay states the rule up front:
explicit state, arrival order. Comparison with device clocks (`client_ts`) was
rejected because clock skew would let a stale phone overwrite a newer edit.

The live CAS stays because it protects an online viewer from silently reverting
a change they did not see. Both rules are tested.

### 4. Plan-generated rows stay check-only

Reconciliation (`sync_for_plan/1`) owns plan-derived rows. In replay:

- `check` is allowed (checking a plan row is how it is bought);
- `update` and `delete` return `{:error, :plan_generated_item}`, matching the
  hidden controls in the live UI and the chat handler's clarify;
- a row that reconciliation removed is a missing UUID: `check`, `update` and
  `delete` return `{:ok, :superseded, nil}` instead of crashing or re-creating
  it;
- a checked plan row survives unapproval and a replayed check is `:unchanged`.

The same guards now live in `update_item/3` and `delete_item/2`, so no surface
can reach a plan row by another route. The outbox has no master-list operation:
Master List moves and check-offs stay online-only (the UI disables them while
offline) rather than inventing an untyped queue path.

### 5. A batch is ordered, bounded, and announces once

`replay_batch/2` applies up to 100 operations in list order. A failed or
rejected operation does not abort the rest. Each result is
`%{index, op, uuid, status, reason}` with status `:applied`, `:unchanged`,
`:superseded`, `:rejected` or `:forbidden`; the client drops settled operations
and keeps only a transport failure for retry.

If anything was applied, the batch emits **one** `{:shopping_list_changed, _}`
broadcast so every other open list reloads once. The acting LiveView also
reloads from the database before replying.

### 6. The PWA caches the shell, never a signed-in page

`priv/static/sw.js` caches the static offline document, manifest and icons, and
uses stale-while-revalidate for `/assets/*`. Navigation requests are
network-only; on failure the worker serves the static `offline.html`.

A cached shopping list, plan, or chat page would outlive logout and could show
one partner's data (or a nutrition-rendered summary) to the next person holding
the phone. No HTML is written to Cache Storage. The offline fallback document
contains no user data and is the same for every visitor.

Signing out clears Cache Storage, every `mise-outbox-*` IndexedDB database and
any `mise:*` local keys before the logout navigation. The outbox database name
is scoped by user id, so a session that expires without a sign-out still cannot
hand its queue to the next account. Clearing the cache would also remove the
static offline shell, so the page asks the worker to re-prime that data-free
shell immediately after clearing; the shell is never personalized.

As defense in depth, the browser pipeline sets `Cache-Control: no-store` on
every HTML response, so the HTTP cache does not retain a signed-in page either.
Static assets bypass the router and keep normal caching.

**Trade-off:** a cold start with no network shows the static offline page, not
the list. Offline writes work on an already-open list, which is the actual
shopping use case (phone in hand, signal drops in the store). Caching list HTML
to make cold-start offline work is explicitly not worth the data-leak risk.

### 7. The client hook owns the queue; the server socket stays the writer

`assets/js/offline.js` (`ShoppingOutbox`) owns IndexedDB and the flush. While
the socket is down it intercepts checkbox clicks, add submits, category changes
and deletes before LiveView sees them, paints the checkbox optimistically, and
stores an explicit operation. On reconnect it flushes in order via
`pushEvent("replay_outbox", ...)`, applies the per-op reply, notes rejected ops,
and asks the LiveView to reload. A transport failure retries with exponential
backoff up to eight attempts; a permanently rejected operation is dropped with
a visible note, never retried forever.

Online interactions keep the existing socket optimistic path and the live CAS.
The hook is not a second writer: it only posts typed operations to the context.

## Alternatives considered

- **Full CRDT or sync engine.** Deferred by `mise-spec.md` §7 until outbox replay
  proves insufficient. At two users and tens of items, last-write-wins is
  adequate and auditable.
- **Reuse the CAS with a retry.** Rejected above: non-idempotent, ambiguous on
  a missing row, and no better convergence at this scale.
- **A JSON write endpoint.** New session/CSRF/rate-limit surface for no gain;
  the authenticated LiveView socket already exists and re-authorizes per event.
- **Cache the list HTML and purge on logout.** Rejected: logout can be skipped
  (crash, expiry, shared device), and stale personal HTML is exactly the
  nutrition/partner leak the project forbids.
- **Background Sync API.** Not implemented in Safari and unnecessary for a
  foreground PWA; a socket reconnect plus an online listener covers the flow.

## Consequences

- Offline add/check/update/delete preserve state across reconnect without
  duplicates; a duplicate flush is harmless.
- Two offline devices converge by server arrival order. That is the documented
  contract, not an accident.
- Reconciliation remains authoritative for plan rows; offline clients can only
  buy them.
- Cache Storage contains no personalized HTML. Sign-out is the cleanup point for
  Cache Storage and the outbox.
- The service-worker `VERSION` must be bumped when the shell list changes.
- Tests: `test/mise/shopping_list_replay_test.exs` covers the boundary and
  conflict rules; `test/mise_web/live/shopping_live_test.exs` covers ordered
  replay, broadcast/reload, duplicate batches and a revoked session;
  `test/mise_web/pwa_test.exs` covers the manifest, worker and offline shell.
