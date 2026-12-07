# Design

## Context

See [proposal.md](proposal.md) for motivation and Phase 2 scope. Phase 1 ([`add-eventing-core`](../add-eventing-core/design.md)) defines the pure, zero-dependency, four-target `moonrockz/eventing` core (`EventStore`, `CheckpointStore`, `SnapshotStore`, `EventStoreError`, `ProposedEvent`, `StoredEvent`, `Snapshot`, `DeciderRunner`, `CatchUpRunner`) and the shared backend-agnostic `EventStore` Conformance Suite under `tests/event-store-conformance/`.

### Verified technical spike constraints

Before authoring this design, an empirical workspace spike verified the exact runtime and compiler constraints for `moonrockz/eventing-sqlite`:

- **`moondb@0.3.3` + `moonsqlite@0.4.3` target gating:** `moonbitstack/moonsqlite@0.4.3` builds on `native` (vendored SQLite C source) and `js` (via `@sqlite.org/sqlite-wasm`), and transitively touches `moonbitlang/async@0.22.11`. Restricting `pkgs/eventing-sqlite/moon.pkg` (and `tests/sqlite-*/moon.pkg`) to `supported_targets = "+native+js"` keeps the workspace's `wasm` and `wasm-gc` targets strictly isolated from `moonbitlang/async@0.22.11`. Never import `moondb/apool` from any `wasm-gc`-enabled package.
- **Per-target `SqliteDriver::open` signature:** `moonsqlite`'s `SqliteDriver::open` is **synchronous** on `native` and **asynchronous** on `js`. Placing both behind one `async` body triggers `unused_async` warnings on `native` under `--deny-warn`; the open path must split cleanly into `open_native.mbt` and `open_js.mbt`.
- **SQLite `BEGIN IMMEDIATE` vs `Driver::begin`:** `moondb`'s `Driver::begin` issues a plain deferred `BEGIN`. Under concurrent readers/writers in WAL mode, upgrading a deferred read transaction to a write lock fails immediately with `SQLITE_BUSY` without honoring `PRAGMA busy_timeout`. All write transactions must issue explicit `BEGIN IMMEDIATE`.
- **Structured SQLite `UNIQUE` error metadata:** On a `UNIQUE` constraint violation, `moonsqlite` raises `DbError::Server` with `kind == Integrity`, `code == Some(2067)` (`SQLITE_CONSTRAINT_UNIQUE`), and `sqlstate == None`.
- **JS SQLite engine:** On `js`, `moonsqlite` loads `@sqlite.org/sqlite-wasm` via the `MOONSQLITE_ENGINE` environment variable and operates in `:memory:`-only mode by default (no file-backed WAL unless an external VFS is mounted).
- **Vendored C compiler warning:** Vendored `sqlite3.c` inside `moonsqlite@0.4.3` emits GCC `-Wdiscarded-qualifiers` under glibc 2.43+. Do not pass global `-Werror` in `cc-flags` (MoonBit's `--deny-warn` remains strictly enforced on all `.mbt` code).

## Goals / Non-Goals

**Goals:**

- Deliver a clean, opt-in `moonrockz/eventing-sqlite` module under `pkgs/eventing-sqlite/` that implements Phase 1's `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts verbatim without modifying `pkgs/eventing/`.
- Enforce Domain Modeling Made Functional at the adapter boundary: validated configuration types, private fields, typed `suberror`s, lossless `Payload` (`Json` and `Binary`) and `EventMetadata` persistence, and zero error-message string matching.
- Support atomic transactional inline projection hooks running inside the exact same `BEGIN IMMEDIATE` transaction as `append`.
- Prove behavioral parity with `InMemoryEventStore` by running the shared Phase 1 `EventStore` Conformance Suite on `native` (`:memory:` and file-backed WAL) and `js` (`:memory:`).

**Non-Goals:**

- Implementing PostgreSQL storage or Docker/testcontainers suites (deferred to Phase 3 `moonrockz/eventing-postgres`).
- Adding an ORM, query builder, or Marten-style Document DB API over SQLite.
- Mounting custom OPFS/Node file-system VFS layers for file-backed SQLite on `js` (callers on `js` use `:memory:` by default).
- Adding background polling daemons or actor/host supervision (deferred to Phases 3 and 4).

## Decisions

We carry the Phase 1 `BankAccount` worked example through Phase 2: an application opens a WAL-mode SQLite file `bank.sqlite` with a `5000` ms busy timeout and an explicit `Clock`, registers an inline `account_balances` SQLite projection, appends `AccountOpened` and `MoneyDeposited` to stream `"account-42"` (category `"account"`), handles a stale `ExpectedVersion::Exact(1)` conflict and an idempotent `EventId` retry, closes and reopens `bank.sqlite`, and resumes a `CatchUpRunner` from `SqliteCheckpointStore` and `SqliteSnapshotStore`.

### MOD-1. Module layout, `+native+js` target isolation, and `preferred_target` (`Owner`)

**Constraint:** `pkgs/eventing/` (`moonrockz/eventing`) must preserve zero external dependencies and pass all four targets (`wasm`, `wasm-gc`, `js`, `native`). Meanwhile, `moonrockz/eventing-sqlite` depends on `moonbitstack/moondb@0.3.3` and `moonbitstack/moonsqlite@0.4.3`, and `mise run lint` runs `moon info` to check `pkg.generated.mbti` freshness using each module's canonical backend (defaulting to `wasm` unless `preferred_target` is set).

**Decision:** Add `pkgs/eventing-sqlite/` as a workspace member in `moon.work` and keep all SQLite test suites in target-gated packages under `tests/`:

| Path | Package | `supported_targets` | Contents |
| --- | --- | --- | --- |
| `pkgs/eventing-sqlite/` | `moonrockz/eventing-sqlite` | `"+native+js"` | `SqliteConfig`, `SqliteDatabase`, `SqliteEventStore`, `SqliteCheckpointStore`, `SqliteSnapshotStore`, `SqliteTransaction`, `SqliteInlineProjection`, pure SQL/row-codec/error-classifier helpers, and target-split `open_native.mbt` / `open_js.mbt` |
| `tests/sqlite-conformance/` | `moonrockz/eventing-tests/sqlite-conformance` | `"+native+js"` | Shared Phase 1 `EventStore` Conformance Suite wired to SQLite factories (`:memory:` on `native` and `js`; file-backed WAL on `native`) |
| `tests/sqlite-acceptance/` | `moonrockz/eventing-tests/sqlite-acceptance` | `"+native+js"` | Gherkin acceptance tests (`moonrockz/moonspec`) for WAL reopen durability, inline projection atomicity/rollback, busy timeout, schema version guard, and `code 2067` normalization |

Module manifest rules for `pkgs/eventing-sqlite/moon.mod`:

- `name = "moonrockz/eventing-sqlite"`
- `version = "0.0.0"` (kept in lockstep with workspace version via `scripts/versions.mbtx`)
- `preferred_target = "native"` so `moon info` generates and validates `pkgs/eventing-sqlite/pkg.generated.mbti` during `mise run lint` (otherwise `moon info` defaults to `wasm`, skips the package, and leaves no committed interface)
- `import { "moonrockz/eventing@0.0.0", "moonbitstack/moondb@0.3.3", "moonbitstack/moonsqlite@0.4.3" }`
- Never import `moondb/apool` anywhere in `moonrockz/eventing-sqlite` or any `wasm-gc`-enabled package (single-connection SQLite needs no async connection pool, and `moondb/apool` pulls `moonbitlang/async` onto `wasm-gc` if referenced from an ungated package).
- Do not pass global `-Werror` in `cc-flags` so vendored `sqlite3.c` compiles cleanly on GCC with glibc 2.43+ (`-Wdiscarded-qualifiers`), while `moon check --deny-warn --target all` continues to reject all MoonBit warnings.
- Register `("pkgs/eventing-sqlite", "moonrockz/eventing-sqlite")` in `scripts/publish.mbtx` and `"moonrockz/eventing-sqlite"` in `scripts/release.mbtx` directly after `moonrockz/eventing` (dependency order).

**Alternatives considered:** Placing pure SQL helpers in a separate four-target subpackage inside `pkgs/eventing-sqlite/`. Rejected for Phase 2 because the SQL statements and row DTOs are concise and pure-testable directly inside `pkgs/eventing-sqlite` on both `native` and `js`, and gating the entire module to `+native+js` eliminates any risk of `wasm-gc` dependency leakage.

### CFG-1. Typed SQLite configuration, target-split opening, and pragma setup (`Owner`)

**Constraint:** Configuration must make invalid storage modes unrepresentable (see [specs/sqlite-connection-schema/spec.md](specs/sqlite-connection-schema/spec.md)), `SqliteDriver::open` is sync on `native` and async on `js`, and `js` supports `:memory:` only by default.

**Decision:** Model configuration with private fields, smart constructors, and algebraic enums:

```moonbit
pub suberror SqliteConfigError {
  EmptyPath
  InvalidPathWhitespace(input~ : String)
  InvalidPathControlChar(input~ : String)
  ReservedMemoryPath
  NegativeBusyTimeout(millis~ : Int)
  BusyTimeoutTooLarge(millis~ : Int, max_millis~ : Int)
}

pub suberror SqliteOpenError {
  UnsupportedTargetStorage(target~ : String, reason~ : String)
  UnsupportedSchemaVersion(found~ : Int, max_supported~ : Int)
  DriverError(reason~ : String)
}

pub struct SqliteFilePath { /* private path : String */ }
pub fn SqliteFilePath::SqliteFilePath(path : String) -> SqliteFilePath raise SqliteConfigError

pub enum FileJournalMode {
  Wal
  Delete
}

pub enum SqliteStorage {
  Memory
  File(path~ : SqliteFilePath, journal_mode~ : FileJournalMode)
}

pub struct BusyTimeout { /* private millis : Int, 0..=3_600_000, default 5000 */ }
pub fn BusyTimeout::BusyTimeout(millis : Int) -> BusyTimeout raise SqliteConfigError
pub fn BusyTimeout::default() -> BusyTimeout

pub struct SqliteConfig { /* private storage, busy_timeout, clock */ }
pub fn SqliteConfig::in_memory(clock~ : Clock) -> SqliteConfig
pub fn SqliteConfig::file(
  path : SqliteFilePath,
  clock~ : Clock,
  journal_mode? : FileJournalMode, // default Wal
) -> SqliteConfig
pub fn SqliteConfig::with_busy_timeout(self : SqliteConfig, timeout : BusyTimeout) -> SqliteConfig
```

- `SqliteFilePath` rejects empty strings, leading/trailing whitespace, NUL/ASCII control characters (`< 0x20` or `0x7F`), and the literal `":memory:"` so callers must choose `SqliteStorage::Memory` explicitly.
- Because `FileJournalMode` lives inside `SqliteStorage::File(...)`, asking for WAL mode on an in-memory database is unrepresentable at compile time.
- **Target-split opening (`open_native.mbt` / `open_js.mbt`):** Configure `pkgs/eventing-sqlite/moon.pkg` with:
  ```moonbit
  options(
    targets: {
      "open_native.mbt": ["native"],
      "open_js.mbt": ["js"],
    },
  )
  ```
  - `open_native.mbt` calls the synchronous `@moonsqlite.SqliteDriver::open(...)` without an unnecessary `async` annotation (avoiding `unused_async` warnings under `--deny-warn` on `native`), initializes connection pragmas and schema, and exposes `SqliteDatabase::open` (plus optional synchronous `SqliteDatabase::open_sync` on `native`).
  - `open_js.mbt` rejects `SqliteStorage::File(...)` with `SqliteOpenError::UnsupportedTargetStorage(target="js", reason=...)` and calls the asynchronous `@moonsqlite.SqliteDriver::open(...)` backed by `@sqlite.org/sqlite-wasm` (`MOONSQLITE_ENGINE`) for `SqliteStorage::Memory`.
  - Shared pragma initialization and schema bootstrap helpers live in target-neutral `.mbt` files invoked by both `open_native.mbt` and `open_js.mbt`, keeping the sync/async driver boundary strictly localized to those two files with zero `unused_async` warnings on either target.
- **Connection pragma initialization:** Immediately upon opening, execute:
  1. `PRAGMA foreign_keys = ON;`
  2. `PRAGMA busy_timeout = <busy_timeout.millis()>;`
  3. If `SqliteStorage::File(journal_mode=Wal, ..)`: `PRAGMA journal_mode = WAL;` (and `PRAGMA synchronous = NORMAL;` for WAL durability/throughput balance); if `File(journal_mode=Delete, ..)`: `PRAGMA journal_mode = DELETE;`. Never issue `PRAGMA journal_mode = WAL;` for `SqliteStorage::Memory`.
- **Safe close lifecycle and exclusive connection gate:** `SqliteDatabase` owns a single async FIFO exclusive connection gate (a lightweight waiter queue / mutex permit shared by every store wrapper and database SQL helper) and a `closed : Bool` flag. Every top-level operation acquires exclusive ownership of the connection before checking `closed` and issuing SQL, and releases ownership in a guaranteed cleanup path on exit. `close()` acquires the gate so it waits for any in-flight transaction to finish, marks `closed = true`, closes the driver idempotently, and ensures every subsequent store operation raises `EventStoreError::StorageError(reason="SQLite database is closed")`.

**Alternatives considered:** Accepting raw `String` paths (`":memory:"` vs `"bank.sqlite"`) and an optional `wal : Bool` flag. Rejected because it violates Domain Modeling Made Functional and allows invalid combinations such as `(path=":memory:", wal=true)` or empty paths to reach SQLite at runtime.

### SQL-1. Dialect-native `STRICT` schema and `PRAGMA user_version` guard (`Owner`)

**Constraint:** Every table must use dialect-native SQLite `STRICT` typing (no ORM), guarantee monotonic `GlobalPosition` via `INTEGER PRIMARY KEY AUTOINCREMENT`, enforce per-stream optimistic concurrency via composite `UNIQUE (stream_id, stream_version)`, and round-trip every Phase 1 `StoredEvent[Payload]`, `Checkpoint`, and `Snapshot` field losslessly (see [specs/sqlite-connection-schema/spec.md](specs/sqlite-connection-schema/spec.md) and [specs/sqlite-event-store/spec.md](specs/sqlite-event-store/spec.md)).

**Decision:** Bootstrap three `STRICT` tables and one category index inside an idempotent `BEGIN IMMEDIATE` transaction guarded by `PRAGMA user_version` (`CURRENT_SCHEMA_VERSION = 1`):

```sql
CREATE TABLE IF NOT EXISTS eventing_events (
  global_position INTEGER PRIMARY KEY AUTOINCREMENT,
  event_id        TEXT    NOT NULL UNIQUE,
  stream_id       TEXT    NOT NULL,
  stream_type     TEXT,
  stream_version  INTEGER NOT NULL CHECK (stream_version >= 1),
  event_type      TEXT    NOT NULL,
  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  recorded_at     INTEGER NOT NULL CHECK (recorded_at >= 0),
  correlation_id  TEXT,
  causation_id    TEXT,
  metadata_json   TEXT    NOT NULL,
  payload_kind    TEXT    NOT NULL CHECK (payload_kind IN ('json', 'binary')),
  content_type    TEXT,
  payload_json    TEXT,
  payload_blob    BLOB,
  UNIQUE (stream_id, stream_version),
  CHECK (
    (payload_kind = 'json' AND payload_json IS NOT NULL AND payload_blob IS NULL AND content_type IS NULL) OR
    (payload_kind = 'binary' AND payload_json IS NULL AND payload_blob IS NOT NULL AND content_type IS NOT NULL)
  )
) STRICT;

CREATE INDEX IF NOT EXISTS idx_eventing_events_stream_type_global_pos
  ON eventing_events (stream_type, global_position)
  WHERE stream_type IS NOT NULL;

CREATE TABLE IF NOT EXISTS eventing_checkpoints (
  projection_name TEXT    PRIMARY KEY,
  global_position INTEGER NOT NULL CHECK (global_position >= 1),
  updated_at      INTEGER NOT NULL CHECK (updated_at >= 0)
) STRICT;

CREATE TABLE IF NOT EXISTS eventing_snapshots (
  stream_id       TEXT    PRIMARY KEY,
  stream_version  INTEGER NOT NULL CHECK (stream_version >= 1),
  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  payload_kind    TEXT    NOT NULL CHECK (payload_kind IN ('json', 'binary')),
  content_type    TEXT,
  payload_json    TEXT,
  payload_blob    BLOB,
  recorded_at     INTEGER NOT NULL CHECK (recorded_at >= 0),
  CHECK (
    (payload_kind = 'json' AND payload_json IS NOT NULL AND payload_blob IS NULL AND content_type IS NULL) OR
    (payload_kind = 'binary' AND payload_json IS NULL AND payload_blob IS NOT NULL AND content_type IS NOT NULL)
  )
) STRICT;
```

- **Schema version check:** On open, read `PRAGMA user_version;`:
  - `0`: Execute the `CREATE TABLE IF NOT EXISTS` and `CREATE INDEX IF NOT EXISTS` DDL inside `BEGIN IMMEDIATE`, then execute `PRAGMA user_version = 1;` and `COMMIT`.
  - `1`: Schema is already initialized; run idempotent `CREATE ... IF NOT EXISTS` verification or proceed cleanly without touching data.
  - `> 1`: Raise `SqliteOpenError::UnsupportedSchemaVersion(found~, max_supported=1)` without modifying the database.
- **Boundary DTO mapping:** Keep internal row structs (`EventRow`, `SnapshotRow`) strictly separate from Phase 1 domain types. Pure helper functions (`encode_proposed_row`, `decode_event_row`, `encode_snapshot_row`, `decode_snapshot_row`) translate between SQLite row columns and Phase 1 smart constructors (`StreamId`, `StreamType`, `StreamVersion`, `GlobalPosition`, `EventId`, `EventType`, `SchemaVersion`, `Timestamp`, `CorrelationId`, `CausationId`, `ContentType`, `EventMetadata`, `Payload`, `StoredEvent[Payload]`, `Snapshot`). Any corrupt row violating a domain invariant raises `EventStoreError::StorageError` rather than panicking.
- **Metadata encoding:** `EventMetadata`'s custom `String -> String` entries serialize as a JSON object string into `metadata_json` (`"{}"` when empty), while `correlation_id` and `causation_id` sit in dedicated nullable `TEXT` columns for direct SQL inspection and indexing.
- **Query shapes:**
  - `stream_version(stream_id)`: `SELECT stream_version FROM eventing_events WHERE stream_id = ? ORDER BY stream_version DESC LIMIT 1` (uses `UNIQUE (stream_id, stream_version)` index).
  - `read_stream(stream_id, Forward)`: `WHERE stream_id = ? [AND stream_version >= ?] ORDER BY stream_version ASC [LIMIT ?]`.
  - `read_stream(stream_id, Backward)`: `WHERE stream_id = ? [AND stream_version <= ?] ORDER BY stream_version DESC [LIMIT ?]`.
  - `read_all`: `WHERE global_position > ? [AND stream_type = ?] ORDER BY global_position ASC [LIMIT ?]` (uses primary key or `idx_eventing_events_stream_type_global_pos`).
  - `CheckpointStore::save` / `SnapshotStore::save`: `INSERT INTO ... ON CONFLICT(...) DO UPDATE SET ...` inside `BEGIN IMMEDIATE` (with `updated_at` stamped from the injected `Clock` for checkpoints).

See [SQLite append and read data flow](#sqlite-append-and-read-data-flow) for how rows move between domain types, `STRICT` tables, and inline projections.

#### SQLite append and read data flow

```mermaid
flowchart LR
  Prop["ProposedEvent + ExpectedVersion"] --> Pre["Pure batch EventId check"]
  Pre --> Tx["BEGIN IMMEDIATE"]
  Tx --> Head["Read stream head (version, global_pos)"]
  Head -->|"Mismatch"| Idem{"Committed slice matches EventIds?"}
  Idem -->|"Yes"| RollIdem["ROLLBACK -> return original AppendResult"]
  Idem -->|"No"| Conflict["ROLLBACK -> raise ConcurrencyConflict"]
  Head -->|"Matches"| Ins["INSERT eventing_events (RETURNING global_position)"]
  Ins -->|"code 2067"| Norm["Classify from DB state -> DuplicateEventId / ConcurrencyConflict"]
  Ins -->|"OK"| Hooks["Run SqliteInlineProjection hooks on SqliteTransaction"]
  Hooks -->|"Error"| RollErr["ROLLBACK -> propagate EventStoreError"]
  Hooks -->|"OK"| Commit["COMMIT -> return AppendResult"]
```

**Alternatives considered:** Storing both JSON and binary payloads in a single `BLOB` column with a custom binary framing envelope, or skipping `STRICT`. Rejected because `STRICT` with explicit `payload_json TEXT` + `payload_blob BLOB` + `CHECK` constraint keeps JSON human-queryable via SQLite `json_extract(...)` for inline projections and debugging while guaranteeing type safety at the database engine level.

### TXN-1. Explicit `BEGIN IMMEDIATE`, idempotent retry, and `code 2067` normalization (`Owner`)

**Constraint:** `moondb`'s `Driver::begin` issues plain `BEGIN`, which causes mid-transaction `SQLITE_BUSY` lock-upgrade failures under WAL contention. In addition, SQLite's `BEGIN IMMEDIATE` and `PRAGMA busy_timeout` only serialize *separate* SQLite connections—they do **not** serialize two concurrent async callers sharing one `SqliteDatabase` connection (if append A yields inside an async inline projection hook, append B's `BEGIN IMMEDIATE` fails with a nested-transaction error, an unconditional rollback could abort A's transaction, and concurrent reads or checkpoint saves could join A's uncommitted transaction). Furthermore, `CODING_STANDARDS.md` prohibits matching on error message text, yet SQLite uses `code 2067` (`SQLITE_CONSTRAINT_UNIQUE`) for both `(stream_id, stream_version)` and `event_id` uniqueness violations (see [specs/sqlite-connection-schema/spec.md](specs/sqlite-connection-schema/spec.md) and [specs/sqlite-event-store/spec.md](specs/sqlite-event-store/spec.md)).

**Decision:** Never call `Driver::begin` for write transactions. Serialize all top-level operations sharing a `SqliteDatabase` through the database's exclusive async connection gate (FIFO permit), and implement an internal `with_immediate_transaction` helper that:

1. Acquires exclusive connection ownership on `SqliteDatabase` (held for the entire transaction boundary—including all inline projection hooks—until `COMMIT` or `ROLLBACK` completes, and released in a guaranteed cleanup path).
2. Verifies the database is not closed and executes raw `BEGIN IMMEDIATE`. Only after `BEGIN IMMEDIATE` succeeds does it mark the transaction active (`in_tx = true`), so a failed `BEGIN IMMEDIATE` never issues a stray `ROLLBACK`.
3. Runs the transaction closure using the already-owned connection, executes `COMMIT` on success, or executes `ROLLBACK` if `in_tx` is true and any step raises an error before re-raising.

All non-transactional reads (`read_stream`, `read_all`, `stream_version`, `CheckpointStore::load`, `SnapshotStore::load`) and `SqliteDatabase` SQL helpers (`execute`, `query`, `query_one`) acquire the exact same `SqliteDatabase` exclusive connection gate so they never run while another caller's `BEGIN IMMEDIATE` transaction is open.

Step-by-step `append` flow for `"account-42"`:

1. **Pure batch duplicate precheck (before SQL):** Scan `events` for duplicate `EventId` values within the incoming batch. If found, raise `EventStoreError::DuplicateEventId(stream_id~, event_id~)` immediately without acquiring the connection gate or opening a transaction.
2. **Acquire exclusive connection gate and write lock:** Acquire `SqliteDatabase`'s exclusive connection permit, then execute `BEGIN IMMEDIATE`. (The connection permit serializes concurrent async callers sharing this `SqliteDatabase`; `BEGIN IMMEDIATE` + `PRAGMA busy_timeout` serializes separate connections to the same file-backed database.)
3. **Read current stream head:** Query `SELECT stream_version, global_position FROM eventing_events WHERE stream_id = ? ORDER BY stream_version DESC LIMIT 1` to obtain `(actual_version : StreamVersion?, last_stream_global_pos : GlobalPosition?)`.
4. **Evaluate `ExpectedVersion`:**
   - Compute whether `expected_version` matches `actual_version` (`Any` always matches; `NoStream` matches `None`; `StreamExists` matches `Some(_)`; `Exact(v)` matches `Some(v)`).
   - **Mismatch path (`NoStream` or `Exact(v)` with non-empty `events`):** Compute `expected_start = 1` (for `NoStream`) or `v + 1` (for `Exact(v)`). Query committed rows on `stream_id` with `stream_version >= expected_start ORDER BY stream_version ASC LIMIT events.length()`.
     - If the returned slice has exact length `events.length()` and every `row.event_id == events[i].event_id` in order: `ROLLBACK` (nothing was written) and return the reconstructed original `AppendResult` (`next_expected_version` = last slice `stream_version`, `last_global_position` = last slice `global_position`, `recorded_events` = decoded slice).
     - Otherwise: `ROLLBACK` and raise `EventStoreError::ConcurrencyConflict(stream_id~, expected=expected_version, actual=actual_version)`.
   - **Mismatch path (`StreamExists` on absent stream, or empty `events` with mismatch):** `ROLLBACK` and raise `EventStoreError::ConcurrencyConflict(stream_id~, expected=expected_version, actual=actual_version)`.
5. **Empty `events` fast path:** If `events.is_empty()` after precondition passes, `COMMIT` (or `ROLLBACK` read-only) and return `AppendResult` with empty `recorded_events`, `next_expected_version = actual_version`, and `last_global_position = last_stream_global_pos`.
6. **Insert batch & stamp timestamps:** Obtain `recorded_at = clock.now()` once for the batch (matching Phase 1's deterministic clock contract). For each `ProposedEvent` at index `i`, compute `next_version = base_version + i + 1` and execute `INSERT INTO eventing_events (...) VALUES (...) RETURNING global_position` (SQLite 3.35+ supports `RETURNING`; `STRICT` requires SQLite 3.37+, so `RETURNING` is guaranteed available). Collect the finalized `StoredEvent[Payload]` values.
7. **Structured `code 2067` normalization (zero message parsing):** If an `INSERT` fails with `moondb::DbError::Server(kind=Integrity, code=Some(2067), sqlstate=None, ..)`:
   - Query `SELECT 1 FROM eventing_events WHERE event_id = ? LIMIT 1` for the failing event's `event_id`.
   - If a row exists: `ROLLBACK` and raise `EventStoreError::DuplicateEventId(stream_id~, event_id~)`.
   - Otherwise (a `(stream_id, stream_version)` collision): query current `MAX(stream_version)` for `stream_id`, `ROLLBACK`, and raise `EventStoreError::ConcurrencyConflict(stream_id~, expected=expected_version, actual=current_actual)`.
   - Any other `DbError` (such as `SQLITE_BUSY` after `busy_timeout` expires, I/O error, or disk full) triggers `ROLLBACK` and maps to `EventStoreError::StorageError(reason~)`.
8. **Run inline projections & commit:** Execute registered `SqliteInlineProjection` hooks in order (see [PROJ-1](#proj-1-transactional-inline-projection-hooks-over-scoped-sqlitetransaction-call)), then execute `COMMIT` and return `AppendResult`.

See [Write-serialized append and inline projection sequence](#write-serialized-append-and-inline-projection-sequence) for the full interaction order.

#### Write-serialized append and inline projection sequence

```mermaid
sequenceDiagram
  participant Caller as Caller / DeciderRunner
  participant Store as SqliteEventStore
  participant Gate as SqliteDatabase Gate
  participant SQLite as SQLite (moonsqlite)
  participant Hook as SqliteInlineProjection

  Caller->>Store: append("account-42", Exact(1), [MoneyDeposited], stream_type=Some("account"))
  Store->>Store: Check duplicate EventIds within batch (pure)
  Store->>Gate: acquire exclusive connection permit
  Gate-->>Store: permit granted
  Store->>SQLite: BEGIN IMMEDIATE
  Store->>SQLite: SELECT stream_version, global_position ... LIMIT 1
  SQLite-->>Store: actual = Some(1)
  Store->>SQLite: INSERT INTO eventing_events ... RETURNING global_position
  SQLite-->>Store: global_position = 2
  Store->>Hook: apply(tx, [StoredEvent(v=2, pos=2)])
  Hook->>SQLite: INSERT INTO account_balances ... ON CONFLICT DO UPDATE
  alt Hook succeeds
    Hook-->>Store: Ok(())
    Store->>SQLite: COMMIT
    Store->>Gate: invalidate tx and release permit
    Store-->>Caller: AppendResult(v=2, pos=2, recorded_events)
  else Hook raises EventStoreError
    Hook-->>Store: raise EventStoreError
    Store->>SQLite: ROLLBACK
    Store->>Gate: invalidate tx and release permit
    Store-->>Caller: raise EventStoreError (events + balance rolled back)
  end
```

**Failure and recovery behavior:**
- `ROLLBACK` runs only when `BEGIN IMMEDIATE` actually succeeded (`in_tx == true`), preventing a failed `BEGIN IMMEDIATE` from issuing a stray rollback.
- If `ROLLBACK` itself fails after a fatal driver error (for example, lost connection), preserve and propagate the original `EventStoreError` rather than masking it with a secondary rollback error, and still release the `SqliteDatabase` connection permit in cleanup.
- Because `SqliteDatabase`'s exclusive connection gate serializes concurrent async callers on the same connection while `BEGIN IMMEDIATE` + `PRAGMA busy_timeout` serializes separate connections on `bank.sqlite`, concurrent writers cleanly queue and resolve stale expectations as typed `ConcurrencyConflict` for `DeciderRunner` retry loops.

**Alternatives considered:** Relying on `Driver::begin`, or matching `"UNIQUE constraint failed: eventing_events.event_id"` in SQLite error strings. Rejected because `Driver::begin` causes unretried `SQLITE_BUSY` lock-upgrade failures under WAL concurrency, and matching error message text violates `CODING_STANDARDS.md` and breaks across SQLite versions.

### PROJ-1. Transactional inline projection hooks over scoped `SqliteTransaction` (`Call`)

**Constraint:** Single-node SQLite applications often want read-your-own-writes consistency—updating a local SQLite read-model table (such as `account_balances` for `"account-42"`) inside the exact same transaction as `EventStore::append` without changing how `DeciderRunner` calls the Phase 1 `EventStore` trait (see [specs/sqlite-inline-projections/spec.md](specs/sqlite-inline-projections/spec.md)).

**Decision:** Introduce a scoped `SqliteTransaction` handle and an open `SqliteInlineProjection` trait (with a functional constructor `SqliteInlineProjection::from_fn`), registered on `SqliteEventStore` at construction time:

```moonbit
pub struct SqliteTransaction {
  // private handle to the active BEGIN IMMEDIATE connection
  // exposes only parameterized SQL methods:
  // async execute(Self, sql : String, params : ReadOnlyArray[@moondb.DbValue]) -> Int raise EventStoreError
  // async query(Self, sql : String, params : ReadOnlyArray[@moondb.DbValue]) -> ReadOnlyArray[@moondb.DbRow] raise EventStoreError
  // async query_one(Self, sql : String, params : ReadOnlyArray[@moondb.DbValue]) -> @moondb.DbRow? raise EventStoreError
}

pub(open) trait SqliteInlineProjection {
  async apply(
    Self,
    tx : SqliteTransaction,
    events : ReadOnlyArray[StoredEvent[Payload]],
  ) -> Unit raise EventStoreError
}
```

- `SqliteDatabase::event_store(self, inline_projections? : ReadOnlyArray[&SqliteInlineProjection]) -> SqliteEventStore` (or immutable builder `SqliteEventStore::with_inline_projection`) binds ordered hooks to the store.
- Because hooks are bound on `SqliteEventStore`, `DeciderRunner` (which takes any `&EventStore`) automatically gets atomic inline read-model updates on every committed command with zero Phase 1 API changes.
- `SqliteTransaction` operates directly on the **already-owned** connection held by the enclosing `with_immediate_transaction` permit (never re-acquiring the outer `SqliteDatabase` gate) and tracks an active flag that is invalidated immediately before `COMMIT` or `ROLLBACK` releases the permit—if a hook retains and invokes an escaped `SqliteTransaction` after `apply` returns, every call fails deterministically with `EventStoreError::StorageError`.
- `SqliteTransaction` does **not** expose `begin`, `commit`, `rollback`, or raw `SqliteDriver` access, preventing hooks from inadvertently terminating the enclosing `BEGIN IMMEDIATE` transaction via API calls. Document that inline projection hooks MUST use the provided `tx : SqliteTransaction` and MUST NOT invoke outer `SqliteDatabase`, `SqliteEventStore`, `SqliteCheckpointStore`, or `SqliteSnapshotStore` methods inside `apply` (which would deadlock waiting for the outer connection permit).
- Hooks run in registration order **only** for newly committed non-empty batches (never on empty `events`, never on `ConcurrencyConflict`, and never on idempotent `EventId` retries).
- `SqliteDatabase` also exposes scoped SQL helpers (`execute`, `query`, `query_one`) synchronized through the same exclusive connection gate so callers can create their own projection tables (such as `CREATE TABLE IF NOT EXISTS account_balances (...) STRICT`) and query them safely outside `append`.

**Alternatives considered:** Passing inline projections as an extra parameter on a SQLite-only `append_with_projections` method only, or forcing all projections through async `CatchUpRunner`. Rejected having only a separate append method because `DeciderRunner` invokes the Phase 1 `EventStore::append` trait directly; rejected forcing catch-up-only because atomic same-transaction read models are a primary strength of embedded SQLite.

### TEST-1. Shared Phase 1 Conformance Suite wiring, acceptance tests, and `js` CI setup (`Call`)

**Constraint:** Every `EventStore` implementation must pass the identical Phase 1 Conformance Suite (`tests/event-store-conformance/`), zero executed tests on any target leg is a failure, and `js` requires `@sqlite.org/sqlite-wasm` exposed via `MOONSQLITE_ENGINE` (see [specs/sqlite-event-store/spec.md](specs/sqlite-event-store/spec.md)).

**Decision:**

1. **Shared conformance execution (`tests/sqlite-conformance/`, `supported_targets = "+native+js"`):**
   - Import `moonrockz/eventing-tests/event-store-conformance` (`ConformanceHarness`, `run_all_conformance_checks`) and `moonrockz/eventing-sqlite`.
   - On both `native` and `js`, run `run_all_conformance_checks` with a `:memory:` `SqliteDatabase` factory (fresh isolated database per conformance case, closed after each case).
   - On `native` (via target-gated `conformance_native_test.mbt` using `options(targets: { "conformance_native_test.mbt": ["native"] })`), additionally run `run_all_conformance_checks` with a file-backed WAL `SqliteDatabase` factory using a fresh temp directory per case (cleaned up in `defer`).
2. **SQLite-specific Gherkin acceptance tests (`tests/sqlite-acceptance/`, `supported_targets = "+native+js"`):**
   - Use `moonrockz/moonspec` and `moonrockz/expect` to verify SQLite-specific behaviors beyond the backend-agnostic conformance suite:
     - File-backed WAL durability across `close()` and reopen (`native`) for events, checkpoints, snapshots, and inline projection tables.
     - Inline projection multi-hook ordering, atomic rollback when hook 2 fails, zero re-invocation on idempotent `EventId` retry, and a same-database concurrent async call regression test (append A yielding inside an async inline projection hook while append B, `read_stream`, and `CheckpointStore::save` execute concurrently on the same `SqliteDatabase`, proving FIFO serialization without nested-transaction errors, cross-caller rollback, or uncommitted reads) (`native` and `js`).
     - Pragma enforcement (`foreign_keys`, `busy_timeout`, `journal_mode=wal` on file-backed `native`), unsupported schema version rejection, and `js` rejection of `SqliteStorage::File` with `UnsupportedTargetStorage`.
     - Deterministic `code 2067` normalization (`DuplicateEventId` vs `ConcurrencyConflict`) and closed-database `StorageError`.
3. **Unit tests inside `pkgs/eventing-sqlite/`:**
   - Boundary tests for `SqliteFilePath`, `BusyTimeout`, `SqliteStorage`, and `SqliteConfig`.
   - Pure unit tests for SQL row encoding/decoding (`Payload::Json`, `Payload::Binary`, `EventMetadata`) and structured `DbError` classification (`code 2067` with `kind == Integrity` and `sqlstate == None`).
4. **CI configuration for `js` (`@sqlite.org/sqlite-wasm` + `MOONSQLITE_ENGINE`):**
   - Update `.github/workflows/ci.yml` on the `test` job (when `matrix.target == 'js'`) to install and cache `@sqlite.org/sqlite-wasm` (pinned version compatible with `moonsqlite@0.4.3`, cached via `actions/cache` keyed on the pinned package spec or lockfile) and export `MOONSQLITE_ENGINE` pointing to the installed `@sqlite.org/sqlite-wasm` entry point before running `mise run test -- js`.
   - Document the exact local developer setup (`npm` / `MOONSQLITE_ENGINE`) in `pkgs/eventing-sqlite/README.mbt.md` so running `mise run test -- js` locally matches CI identically.

**Alternatives considered:** Skipping SQLite tests on `js` in CI or duplicating conformance assertions inside `pkgs/eventing-sqlite/`. Rejected because `js` is an explicitly supported target (`+native+js`), zero-test skips violate `CODING_STANDARDS.md`, and duplicating conformance tests risks behavioral drift from `InMemoryEventStore`.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Vendored `sqlite3.c` in `moonsqlite@0.4.3` emits GCC `-Wdiscarded-qualifiers` under glibc 2.43+. | Never pass global `-Werror` in `cc-flags`; keep MoonBit compiler strictness via `moon check --deny-warn --target all`. |
| Missing `@sqlite.org/sqlite-wasm` or unset `MOONSQLITE_ENGINE` causes `js` SQLite tests to fail in CI or local dev. | Pin and cache `@sqlite.org/sqlite-wasm` in `.github/workflows/ci.yml` with `MOONSQLITE_ENGINE` exported for the `js` test leg, and document the exact local setup in `pkgs/eventing-sqlite/README.mbt.md`. |
| `js` target cannot open file-backed WAL databases without a mounted VFS. | Fail fast in `open_js.mbt` with typed `SqliteOpenError::UnsupportedTargetStorage(target="js", ..)` and cover both the `:memory:` success path and file-path rejection in `js` tests. |
| Importing `moondb/apool` or `moonsqlite` from a `wasm-gc`-enabled package breaks workspace `wasm-gc` builds via `moonbitlang/async@0.22.11`. | Gate every SQLite package (`pkgs/eventing-sqlite/`, `tests/sqlite-conformance/`, `tests/sqlite-acceptance/`) with `supported_targets = "+native+js"`, never import `moondb/apool`, and verify `mise run check` across all four targets in Task Group 1. |
| `moon info` defaults to `wasm` and skips `+native+js` modules, hiding stale interfaces. | Set `preferred_target = "native"` in `pkgs/eventing-sqlite/moon.mod` so `mise run lint` checks `pkgs/eventing-sqlite/pkg.generated.mbti` automatically. |
| An inline projection hook could embed raw `COMMIT` or `ROLLBACK` SQL text inside `tx.execute(...)`. | Keep `SqliteTransaction` free of transaction-control methods, document the single-transaction contract clearly, and surface any unexpected transaction-state error on outer `COMMIT`/`ROLLBACK` cleanly as `EventStoreError::StorageError`. |
| Concurrent async tasks sharing one `SqliteDatabase` can interleave across `await` points (such as async inline projection hooks), causing SQLite nested-transaction failures, cross-caller rollbacks, or dirty reads. | Guard all `SqliteDatabase`, `SqliteEventStore`, `SqliteCheckpointStore`, and `SqliteSnapshotStore` operations with a single FIFO exclusive connection gate held across the entire `BEGIN IMMEDIATE` transaction; run `SqliteTransaction` directly on the already-owned connection with post-transaction invalidation; and verify with a same-database concurrent-call regression test. |
| Heavy concurrent multi-connection writes on a file-backed database could exceed `busy_timeout`. | Default `BusyTimeout` to `5000` ms, use `BEGIN IMMEDIATE` so SQLite honors `busy_timeout` upfront, enable WAL mode on file-backed DBs, and map exhausted busy waits cleanly to `EventStoreError::StorageError`. |
