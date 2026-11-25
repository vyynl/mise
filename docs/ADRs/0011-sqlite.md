# ADR 0011 — SQLite as the only datastore

**Status:** Accepted (2026-11-25)
**Context:** `mise-spec.md` §2 and §7 specify SQLite (WAL) for a single-household
deployment of 4–10 concurrent users on one node, with Oban background jobs and a
nightly logical backup. The application is self-hosted under Portainer behind
whatever networking the operator uses.

## Decision

Use one SQLite database file (`DATABASE_PATH`, default `/data/mise.db`) in WAL
mode with a 5-second busy timeout, through `ecto_sqlite3`/Exqlite. Oban runs with
`Oban.Engines.Lite`. Backups are `VACUUM INTO` snapshots (ADR 0013).

```
Phoenix / LiveView ── Ecto ── SQLite (WAL, one file)
                          │
                          ├── Oban (Lite engine, same file)
                          └── VACUUM INTO → /data/backups/*.db
```

## Why

- **Operational fit.** One container, one volume, no database service to
  provision, patch or network. Restore is copying a file.
- **Load.** A household writes at human pace. WAL lets readers proceed during a
  write; the pool serializes writes through SQLite's single writer. Ten users
  are far below the point where a client/server database earns its cost.
- **Portability.** The database, backups and tests are the same file format.
  `mix test` runs against a throwaway SQLite file with no external service.
- **Oban Lite.** Background jobs share the database and survive restarts without
  a second queue backend.

## Alternatives considered

- **PostgreSQL** — better concurrency and operational tooling, but another
  service, credential set and backup procedure for a workload that does not need
  it. Revisit only if the household grows or multi-node deployment becomes real.
- **MySQL/MariaDB** — same trade-off without a compelling advantage here.
- **DuckDB / embedded analytical store** — wrong write/concurrency model for the
  planner's transactional writes.
- **No database (JSON files)** — loses transactions, constraints, migrations and
  Oban durability.

## Consequences

- **Single writer.** Long write transactions block other writers; keep writes
  short and never hold a transaction across an LLM or HTTP call. `busy_timeout`
  absorbs brief contention.
- **Single node.** SQLite cannot be shared across containers or hosts. Horizontal
  scaling is explicitly out of scope; the deployment is one image and one volume.
- **WAL sidecars.** `-wal` and `-shm` files belong to the database. Restore and
  file-level copies must account for them; `Mise.Backup.restore/2` removes stale
  sidecars and the deployment docs require the app to be stopped.
- **Backups are the availability story.** There is no built-in replication.
  Nightly snapshots plus off-volume copies are the recovery path; the backup job
  verifies each snapshot before pruning.
- **Migrations run at boot.** A single container makes this safe; a future
  multi-node deployment would need a migration gate.
