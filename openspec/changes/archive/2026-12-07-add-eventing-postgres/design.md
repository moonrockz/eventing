# Design

## Context

See [proposal.md](proposal.md) for motivation and Phase 3 scope. Phase 1 (`add-eventing-core`) establishes the zero-dependency four-target core module `moonrockz/eventing` (`pkgs/eventing/`), its async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits, typed `EventStoreError`, and the shared backend-agnostic conformance suite in `tests/event-store-conformance/`.

### Observed empirical spike findings

Before locking the Phase 3 design, a live workspace and Docker spike verified the PostgreSQL stack end to end against PostgreSQL 18.7 on macOS:

- **Driver and target matrix (observed):** `moonbitstack/moondb@0.3.3` root builds on all four targets, while `moonbitstack/moonpostgres@0.7.3` and `moondb/apool` depend on `moonbitlang/async@0.22.11`. Gating driver packages with `supported_targets = "+native+wasm"` keeps the workspace's `wasm-gc` target strictly isolated from `moonbitlang/async@0.22.11` and `moondb/apool`.
- **Unique violation shape (observed):** `moonpostgres@0.7.3` surfaces PostgreSQL `UNIQUE` constraint violations as `DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None`.
- **Placeholder rewriting (observed):** `moonpostgres@0.7.3` rewrites unquoted `?` placeholders into `$1`, `$2`, ..., so PostgreSQL JSONB existence operators `?`, `?|`, and `?&` must be escaped as `??`, `??|`, and `??&`.
- **Notification frame handling (observed):** `moonpostgres`'s `run_statement` discards unexpected `'A'` (`NotificationResponse`) wire frames on regular query connections. Consequently, `LISTEN` and `next_notification()` cannot share or multiplex a connection with regular queries or a query connection pool.
- **Testcontainers runtime sharing (observed):** Published `moonrockz/testcontainers@0.1.0` and `moonrockz/testcontainers-postgres@0.1.0` from mooncakes.io share the exact same `moonbitlang/core/async` event loop with `moonpostgres@0.7.3`, run with zero environment overrides, and clean up containers automatically via Ryuk.

## Goals / Non-Goals

**Goals:**

- Separate pure four-target PostgreSQL configuration, DDL generation, SQL escaping, error-kind normalization, and sequence-gap logic from `+native+wasm` driver I/O so pure logic is verified with unit tests and property laws across `wasm`, `wasm-gc`, `js`, and `native`.
- Implement the exact Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` traits with single-roundtrip atomic appends, lossless JSONB and binary payload fidelity, and zero error-message string matching.
- Provide Marten-inspired inline transactional projections, dedicated-connection `LISTEN`/`NOTIFY` wake-ups, sequence-gap-aware catch-up watermarks, and dedicated-session advisory lock leader election.
- Execute the full Phase 1 `EventStore` Conformance Suite and PostgreSQL acceptance tests against real PostgreSQL in CI (`test-docker` -> `ci-ok`).

**Non-Goals:**

- Implementing a Marten-style Document DB, document session, or LINQ query engine (see [proposal.md](proposal.md)).
- Providing a background daemon supervisor or actor host loop (Phase 4 `moonrockz/moon-lander-eventing` composes the Phase 3 listener, gap tracker, and leader lease primitives into a hosted runtime).
- Modifying `pkgs/eventing/` (`moonrockz/eventing`) traits or adding any external dependency to `pkgs/eventing/moon.mod`.

## Decisions

We carry one worked example across every stage: the `BankAccount` stream `"account-42"` (`StreamType("account")`) persisting `AccountOpened` and `MoneyDeposited` events in schema `"banking"`, updating an inline transactional `account_balances` read table inside the same PostgreSQL commit, emitting a transactional `pg_notify` on channel `"banking_events"`, and driving two redundant async daemon nodes running `AuditSummaryProjection` under a `PgLeaderLease` with sequence-gap-safe catch-up over `event_progression`.

### PKG-1. Workspace module layout and `+native+wasm` target isolation (`Owner`)

**Constraint:** `moonrockz/eventing` (`pkgs/eventing/`) must preserve zero external dependencies and four-target support, and the workspace's `wasm-gc` target must never pull in `moonbitlang/async@0.22.11` or `moondb/apool` (see [specs/postgres-schema-and-config/spec.md](specs/postgres-schema-and-config/spec.md)). At the same time, `scripts/lint-moonbit.mbtx` runs `moon check --deny-warn --target all` and `moon info`, and `scripts/test.mbtx` honors `supported_targets` and skips `// Needs a Docker Engine` packages.

**Decision:** Add `pkgs/eventing-postgres` as a new workspace member in `moon.work`, split cleanly between a four-target pure functional core subpackage and `+native+wasm` driver packages:

| Path | Package | `supported_targets` | Dependencies and contents |
| --- | --- | --- | --- |
| `pkgs/eventing-postgres/sql/` | `moonrockz/eventing-postgres/sql` | All four (`wasm`, `wasm-gc`, `js`, `native`) | Pure config smart constructors (`PgSchemaName`, `TablePrefix`, `PgChannelName`, `AdvisoryLockKey`, `PoolConfig`, `GapPolicy`, `PgStoreConfig`), Marten-inspired DDL generator, JSONB `?` -> `??` escaper, structured `SQLSTATE 23505` classifier, and pure sequence-gap watermark state machine. Imports `moonrockz/eventing` only (never `moondb/apool` or `moonpostgres`). |
| `pkgs/eventing-postgres/` | `moonrockz/eventing-postgres` | `"+native+wasm"` (commented in `moon.pkg`) | `PgEventStore`, `PgCheckpointStore`, `PgSnapshotStore`, `PgTx`, `PgInlineProjection`, `PgNotificationListener`, `PgLeaderCoordinator`, `PgLeaderLease`, `GapAwareCatchUp`, and `PgSchemaBootstrap` built over `moonbitstack/moondb@0.3.3` + `moonbitstack/moonpostgres@0.7.3` + `moonbitlang/async@0.22.11`. Re-exports pure config types from `sql/`. |
| `tests/postgres-laws/` | `moonrockz/eventing-tests/postgres-laws` | All four | Property-based QuickCheck laws for config smart constructors, DDL identifier quoting, JSONB `?` escaping, `SQLSTATE` error normalization, and sequence-gap transitions. Zero Docker dependency. |
| `tests/postgres-conformance/` | `moonrockz/eventing-tests/postgres-conformance` | `"native"` + `// Needs a Docker Engine` | Wires `PgEventStore`, `PgCheckpointStore`, and `PgSnapshotStore` against `moonrockz/testcontainers-postgres@0.1.0` into the shared Phase 1 `tests/event-store-conformance/` harness. |
| `tests/postgres-acceptance/` | `moonrockz/eventing-tests/postgres-acceptance` | `"native"` + `// Needs a Docker Engine` | Gherkin acceptance scenarios (`moonrockz/moonspec`) verifying inline projection atomicity/rollback, dedicated `LISTEN`/`NOTIFY`, concurrent sequence-gap catch-up, stream archiving, JSONB `?` queries, and advisory lock failover against real PostgreSQL. |

Every `moon.pkg` with a `supported_targets` restriction includes a clear top-of-file comment explaining why `wasm-gc` and `js` (or non-native targets for Docker) are excluded. `pkgs/eventing-postgres/moon.mod` shares the workspace version enforced by `scripts/versions.mbtx` and imports `moonrockz/eventing@<version>`, `moonbitstack/moondb@0.3.3`, `moonbitstack/moonpostgres@0.7.3`, and `moonbitlang/async@0.22.11`.

**Alternatives considered:** Placing all code in one `+native+wasm` package with no four-target `sql/` package, or importing `moondb/apool` in a four-target root package. Rejected the single-package layout because moving pure SQL/DDL/gap logic into `sql/` enables four-target unit tests and QuickCheck laws without Docker; rejected importing `moondb/apool` in a four-target package because it breaks `wasm-gc` compilation.

### CFG-1. Validated PostgreSQL configuration primitives and JSONB operator escaping (`Call`)

**Constraint:** PostgreSQL schema names, table prefixes, and `LISTEN`/`NOTIFY` channels interpolate into DDL or `LISTEN` statements, and `moonpostgres@0.7.3` rewrites unquoted `?` to `$n` (see [specs/postgres-schema-and-config/spec.md](specs/postgres-schema-and-config/spec.md)). Domain Modeling Made Functional prohibits raw strings, raw integers, or `validate_*` helpers.

**Decision:** Define immutable smart-constructor types with private fields and typed `suberror` failures in `moonrockz/eventing-postgres/sql`:

- **`PgSchemaName`:** Lowercase/mixed safe PostgreSQL identifier (`[A-Za-z_][A-Za-z0-9_]*`, 1..=63 ASCII bytes, matching PostgreSQL's `NAMEDATALEN - 1`). Default: `PgSchemaName::public_schema()` (`"public"`).
- **`TablePrefix`:** Empty string (valid via `TablePrefix::none()`) or safe identifier prefix `[A-Za-z_][A-Za-z0-9_]*` such that `prefix.length() + 18 <= 63` (guaranteeing the longest table/index identifier fits within 63 bytes). Default: `TablePrefix::default_prefix()` (`"eventing_"`).
- **`PgChannelName`:** Safe PostgreSQL channel identifier (`[A-Za-z_][A-Za-z0-9_]*`, 1..=63 ASCII bytes) used for `LISTEN` / `pg_notify`.
- **`AdvisoryLockKey`:** Immutable `Int64` lock key with explicit constructor `AdvisoryLockKey::from_int64(Int64)` and deterministic 64-bit FNV-1a derivation `AdvisoryLockKey::for_projection(schema : PgSchemaName, projection : ProjectionName) -> AdvisoryLockKey`.
- **`PoolConfig`:** Validated `min_connections >= 0`, `max_connections >= 1`, `min_connections <= max_connections`, and `acquire_timeout_ms : DurationMillis` (`>= 1`).
- **`GapPolicy`:** Validated `stall_warning_threshold : DurationMillis` (`>= 1`, default e.g. 5000 ms, used solely for observability/stall reporting and never to skip active transactions) and `max_gap_span : BatchSize` bounding how many sequence slots a catch-up step inspects.
- **`PgStoreConfig`:** Immutable configuration bundle holding `schema : PgSchemaName`, `table_prefix : TablePrefix`, `notify_channel : PgChannelName?`, `pool : PoolConfig`, and `clock : Clock`, built through immutable `with_*` methods returning new values.
- **Pure JSONB operator escaper (`escape_jsonb_operators(sql : String) -> String`) and typed `PgQuery` builder:**
  - All SQL passed to `PgTx` and `escape_jsonb_operators` uses **PostgreSQL-native `$1`, `$2`, ... positional parameter placeholders** rather than `?` bind placeholders, so unquoted `?`, `?|`, and `?&` in raw SQL unambiguously denote PostgreSQL JSONB existence operators.
  - `escape_jsonb_operators` lexes SQL respecting single-quoted string literals (including `''` escapes), double-quoted identifiers (`""`), dollar-quoted blocks (`$tag$...$tag$`), `--` line comments, and `/* ... */` block comments. Outside literals and comments, it replaces unquoted `?|`, `?&`, and `?` with `??|`, `??&`, and `??` while leaving `$1`, `$2`, ... positional placeholders untouched (through a `RawSql` -> `PgSql` type boundary preventing double escaping).
  - For callers constructing dynamic queries, `PgQuery` separates SQL text fragments (`.sql(fragment)`, which escapes JSONB operators) from typed bind values (`.param(value)`, which appends the next positional bind placeholder `$n` outside operator escaping), making confusion between bind placeholders and JSONB operators unrepresentable at compile time.

**Failure and recovery behavior:** Invalid identifiers, over-length names (> 63 bytes), or out-of-range pool/timeout values fail immediately at configuration parse time with `PgConfigError` naming the field and violated rule before any socket opens.

**Alternatives considered:** Accepting raw `String` for schema/channel names with double-quote escaping at call sites, or asking every caller to manually write `??` in raw SQL. Rejected because raw strings violate Domain Modeling Made Functional and risk SQL injection in DDL/`LISTEN`; manual `??` escaping is error-prone when queries evolve.

### DDL-1. Marten-inspired PostgreSQL schema and idempotent bootstrap (`Owner`)

**Constraint:** The PostgreSQL schema must support single-roundtrip atomic appends, `ExpectedVersion` concurrency, `BIGSERIAL` global ordering, `StreamType` filtering, lossless JSONB and binary payloads, `EventMetadata`, `EventId` idempotency, stream archiving, checkpoints, snapshots, and safe idempotent initialization (see [specs/postgres-schema-and-config/spec.md](specs/postgres-schema-and-config/spec.md)).

**Decision:** Generate deterministic DDL from `(PgSchemaName, TablePrefix)` with four Marten-inspired tables (defaulting to schema `"public"` and prefix `"eventing_"`, or `"banking"."eventing_*"` in our `BankAccount` example):

```sql
CREATE SCHEMA IF NOT EXISTS "banking";

CREATE TABLE IF NOT EXISTS "banking"."eventing_streams" (
  stream_id     TEXT PRIMARY KEY,
  stream_type   TEXT NULL,
  version       BIGINT NOT NULL CHECK (version >= 0),
  is_archived   BOOLEAN NOT NULL DEFAULT FALSE,
  created_at    TIMESTAMPTZ NOT NULL,
  updated_at    TIMESTAMPTZ NOT NULL
);

CREATE TABLE IF NOT EXISTS "banking"."eventing_events" (
  seq_id          BIGSERIAL PRIMARY KEY,
  event_id        TEXT NOT NULL,
  stream_id       TEXT NOT NULL REFERENCES "banking"."eventing_streams"(stream_id),
  stream_version  BIGINT NOT NULL CHECK (stream_version >= 1),
  event_type      TEXT NOT NULL,
  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  payload_kind    TEXT NOT NULL CHECK (payload_kind IN ('jsonb', 'json_raw', 'binary')),
  data            JSONB NULL,
  data_binary     BYTEA NULL,
  content_type    TEXT NULL,
  correlation_id  TEXT NULL,
  causation_id    TEXT NULL,
  metadata        JSONB NOT NULL DEFAULT '{}'::jsonb,
  metadata_raw    BYTEA NULL,
  timestamp       TIMESTAMPTZ NOT NULL,
  CONSTRAINT uq_eventing_events_stream_version UNIQUE (stream_id, stream_version),
  CONSTRAINT uq_eventing_events_event_id UNIQUE (event_id),
  CONSTRAINT ck_eventing_events_payload CHECK (
    (payload_kind = 'jsonb'    AND data IS NOT NULL AND data_binary IS NULL AND content_type IS NULL) OR
    (payload_kind = 'json_raw' AND data IS NULL AND data_binary IS NOT NULL AND content_type IS NULL) OR
    (payload_kind = 'binary'   AND data IS NULL AND data_binary IS NOT NULL AND content_type IS NOT NULL)
  )
);

CREATE INDEX IF NOT EXISTS idx_eventing_streams_type
  ON "banking"."eventing_streams" (stream_type, stream_id)
  WHERE stream_type IS NOT NULL;

CREATE TABLE IF NOT EXISTS "banking"."eventing_event_progression" (
  projection_name TEXT PRIMARY KEY,
  last_seq_id     BIGINT NOT NULL CHECK (last_seq_id >= 1),
  updated_at      TIMESTAMPTZ NOT NULL
);

CREATE TABLE IF NOT EXISTS "banking"."eventing_snapshots" (
  stream_id       TEXT PRIMARY KEY,
  stream_version  BIGINT NOT NULL CHECK (stream_version >= 1),
  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  payload_kind    TEXT NOT NULL CHECK (payload_kind IN ('jsonb', 'json_raw', 'binary')),
  data            JSONB NULL,
  data_binary     BYTEA NULL,
  content_type    TEXT NULL,
  recorded_at     TIMESTAMPTZ NOT NULL,
  CONSTRAINT ck_eventing_snapshots_payload CHECK (
    (payload_kind = 'jsonb'    AND data IS NOT NULL AND data_binary IS NULL AND content_type IS NULL) OR
    (payload_kind = 'json_raw' AND data IS NULL AND data_binary IS NOT NULL AND content_type IS NULL) OR
    (payload_kind = 'binary'   AND data IS NULL AND data_binary IS NOT NULL AND content_type IS NOT NULL)
  )
);
```

Design notes on the schema:
- **No redundant derived columns:** `stream_type` is stored once on `eventing_streams` (set on stream creation and preserved across appends) so `eventing_events` and `eventing_streams` can never contradict each other; `read_all` joins `eventing_events e JOIN eventing_streams s ON s.stream_id = e.stream_id` to project `stream_type` and filter by `StreamType`.
- **Lossless payload union invariant in SQL:** `payload_kind` paired with `ck_eventing_events_payload` and `ck_eventing_snapshots_payload` mirrors `Payload::Json(Json)` vs `Payload::Binary(Bytes, content_type~)` directly in PostgreSQL. Standard JSON payloads (containing no NUL code point `U+0000`) store natively in `data JSONB` (`payload_kind = 'jsonb'`) for full PostgreSQL `JSONB` indexing and `?`/`?|`/`?&` queries; valid RFC 8259 `Payload::Json` values containing `\u0000` (which PostgreSQL `JSONB` explicitly rejects) store their exact UTF-8 JSON bytes in `data_binary BYTEA` with `payload_kind = 'json_raw'` and decode back into `Payload::Json` losslessly. Similarly, `metadata_raw BYTEA NULL` provides a lossless UTF-8 JSON fallback only when custom `EventMetadata` strings contain `U+0000`, keeping `metadata JSONB` native in the normal case.
- **Explicit `Clock` timestamps:** `timestamp` and `recorded_at` are passed as millisecond epoch parameters converted via `to_timestamp($ms / 1000.0)` and read back as `CAST(FLOOR(EXTRACT(EPOCH FROM timestamp) * 1000) AS BIGINT)` so `Timestamp` round-trips deterministically across timezones without depending on database `now()`.
- **Idempotent `PgSchemaBootstrap::ensure_schema(pool, config)`:** Executes all `CREATE SCHEMA IF NOT EXISTS`, `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, and `CREATE OR REPLACE FUNCTION` statements inside a bootstrap transaction guarded by a schema-migration advisory lock (`pg_advisory_xact_lock`) so concurrent app startups never race on DDL.

**Alternatives considered:** Storing all payloads as opaque `BYTEA` (losing native PostgreSQL `JSONB` indexing and Marten-style inspection), or duplicating `stream_type` onto every row of `eventing_events` (risking drift between stream and event rows). Rejected both.

### APP-1. Single-roundtrip atomic append, `ExpectedVersion`, and structured `SQLSTATE 23505` normalization (`Owner`)

**Constraint:** Appending events to `"account-42"` must enforce `ExpectedVersion` (`Any`, `NoStream`, `StreamExists`, `Exact(v)`), return assigned `seq_id` and `stream_version` via `RETURNING`, implement exact Phase 1 `EventId` idempotency and duplicate rejection, run in one database roundtrip on the normal path, and never parse error message text (see [specs/postgres-event-store/spec.md](specs/postgres-event-store/spec.md)).

**Decision:** Install an idempotent PL/pgSQL routine `<schema>.<prefix>append_events(...)` (created by `ensure_schema`) invoked in a single `SELECT ... FROM <schema>.<prefix>append_events(...)` roundtrip, paired with structured `SQLSTATE 23505` defense-in-depth in MoonBit:

1. **Pre-flight pure check (zero roundtrips):** Scan the incoming `ReadOnlyArray[ProposedEvent]` in MoonBit for duplicate `EventId`s. If duplicates exist inside the batch, raise `EventStoreError::DuplicateEventId` immediately before touching PostgreSQL.
2. **Single-roundtrip atomic PL/pgSQL execution:** The routine receives `stream_id`, `stream_type`, `expected_kind` (`'any' | 'no_stream' | 'stream_exists' | 'exact'`), `expected_version`, `recorded_at_ms`, parallel typed arrays for the batch (`event_ids TEXT[]`, `event_types TEXT[]`, `schema_versions INT[]`, `payload_kinds TEXT[]`, `data_jsons JSONB[]`, `data_binaries BYTEA[]`, `content_types TEXT[]`, `correlation_ids TEXT[]`, `causation_ids TEXT[]`, `metadatas JSONB[]`, `metadata_raws BYTEA[]`), and optional `notify_channel TEXT`:
   - Locks or creates the stream row without aborting active transactions on first-append races:
     - Attempts `SELECT version, is_archived, stream_type FROM streams WHERE stream_id = p_stream_id FOR UPDATE`.
     - If absent and `expected_kind IN ('any', 'no_stream')` and batch is non-empty, executes a bounded upsert-lock loop (`INSERT INTO streams (stream_id, stream_type, version, is_archived, created_at, updated_at) VALUES (...) ON CONFLICT (stream_id) DO NOTHING; SELECT version, is_archived, stream_type FROM streams WHERE stream_id = p_stream_id FOR UPDATE`). Because committed streams always have `version >= 1` (empty batches never insert into `streams`), `version = 0` identifies a newly created placeholder row in this transaction, whereas `version >= 1` means a concurrent writer won creation—so `'any'` appends cleanly against `version`, while `'no_stream'` falls directly into the normal idempotent-prefix vs `'conflict'` branch without aborting an enclosing transaction!
   - **Archive check:** If `is_archived = TRUE`, returns status `'archived'` -> mapped directly to `EventStoreError::InvalidStream(stream_id~, reason="stream is archived")`.
   - **ExpectedVersion check + idempotent retry detection:**
     - Computes whether `expected_kind` matches current `version` (for absent stream or newly created placeholder `version = 0`, stream had no prior events).
     - On mismatch for `no_stream` (expected start `1`) or `exact(v)` (expected start `v + 1`) when `array_length(event_ids, 1) > 0`: compares the committed `event_id` slice at `stream_version BETWEEN start_v AND start_v + batch_len - 1` ordered by `stream_version`. If the ordered `event_id` arrays are identical, validates that any supplied `stream_type` matches the locked stream's type (returning `status = 'invalid_stream_type'` on conflict) and otherwise returns `status = 'idempotent'` along with the existing `(seq_id, stream_version, timestamp)` rows (and does NOT emit `pg_notify` or run inline projections!).
     - Otherwise returns `status = 'conflict'` with `actual_version` -> mapped directly to `EventStoreError::ConcurrencyConflict(stream_id~, expected~, actual~)`.
   - **Stream type consistency check:** On an existing stream, if `p_stream_type IS NOT NULL` and either `v_stream_type IS NULL` or `v_stream_type <> p_stream_type`, returns `status = 'invalid_stream_type'` -> mapped directly to `EventStoreError::InvalidStream`.
   - **Empty batch short-circuit:** If `events` is empty and `ExpectedVersion` matched, returns `status = 'ok'` with zero rows without advancing `BIGSERIAL` or modifying `streams`.
   - **Global duplicate `EventId` check:** Checks whether any incoming `event_id` already exists in `events` across all streams (cleaning up any placeholder `version = 0` row if found so a brand-new stream stays absent). If found, returns `status = 'duplicate_event_id'` with the colliding `event_id` -> mapped directly to `EventStoreError::DuplicateEventId(stream_id~, event_id~)`.
   - **Assign `xid8` before sequence allocation:** Calls `PERFORM pg_current_xact_id()` before inserting into `events` so every transaction that allocates a `BIGSERIAL` `seq_id` is guaranteed to already hold a real `xid8` strictly less than `pg_snapshot_xmax` of any later reader snapshot (required by [GAP-1](#gap-1-sequence-gap-aware-catch-up-watermark-tracking-for-bigserial-writers-call)).
   - **Atomic insert with `RETURNING`:** Inserts all batch rows in order via `INSERT INTO events (...) SELECT ... FROM unnest(...) WITH ORDINALITY RETURNING seq_id, stream_version`, updates `streams.version = base_version + batch_len` and `updated_at`, optionally emits `PERFORM pg_notify(notify_channel, jsonb_build_object(...)::text)` when `notify_channel IS NOT NULL` (and when inline projections are not deferring notify until after inline hooks), and returns `status = 'ok'` plus every assigned `(seq_id, stream_version)`.
3. **Structured `SQLSTATE 23505` race normalization with transaction recovery (defense-in-depth):** If a `UNIQUE` violation ever escapes `append_events` (for example from a concurrent external writer), `moonpostgres` surfaces `DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None`. Because an error inside `BEGIN ... COMMIT` puts a PostgreSQL transaction into the aborted state (causing `SQLSTATE 25P02` on any subsequent query), the adapter MUST recover the transaction state first before inspecting stream state or retrying:
   - **Autocommit mode (no inline projections, no outer transaction):** No transaction is aborted; proceed directly to inspection/retry.
   - **Store-owned transaction (inline projections enabled):** Execute `ROLLBACK` immediately so the aborted transaction (and any unpersisted work) is cleared, then run post-conflict inspection on a clean connection or retry `ExpectedVersion::Any` in a fresh transaction.
   - **Caller-owned transaction (`with_transaction` / `append_in_tx`):** Wrap the `append_events` call with `SAVEPOINT eventing_append_sp` (and `RELEASE SAVEPOINT eventing_append_sp` on success). On `SQLSTATE 23505`, execute `ROLLBACK TO SAVEPOINT eventing_append_sp` (and `RELEASE SAVEPOINT eventing_append_sp`) so the caller's outer transaction remains healthy and un-aborted for post-conflict inspection or `Any` retry!
   - After transaction recovery, inspect strictly via structured `kind == Integrity && sqlstate == Some("23505") && code == None` (NEVER inspecting `message` text):
     - For `ExpectedVersion::Any`: checks whether any incoming `EventId` already exists in `events` across all streams (if so, raises `EventStoreError::DuplicateEventId`), and otherwise retries `append_events` (locking the newly committed stream row and appending against its current version, up to a bounded race-retry cap) so `Any` never falsely fails with `ConcurrencyConflict`.
     - For `ExpectedVersion::NoStream` and `ExpectedVersion::Exact(v)`: queries the committed stream rows starting at the expected start version (`1` for `NoStream`, `v + 1` for `Exact(v)`):
       - If the committed `EventId` slice matches the batch in order -> returns the original `AppendResult` (idempotent retry!).
       - Else if `expected.matches(actual_version)` and any incoming `EventId` already exists in `events` across all streams -> raises `EventStoreError::DuplicateEventId`.
       - Else -> raises `EventStoreError::ConcurrencyConflict(stream_id~, expected~, actual~)` with the observed stream version!
     - For `ExpectedVersion::StreamExists`: checks whether any incoming `EventId` already exists in `events` across all streams (raising `EventStoreError::DuplicateEventId`), else raises `EventStoreError::ConcurrencyConflict` if the stream is absent or retries if another writer created it concurrently.
   - Non-`23505` `DbError` values roll back any store-owned transaction (or caller savepoint) and map to `EventStoreError::StorageError` (preserving structured diagnostic metadata).

**Alternatives considered:** Multi-roundtrip client-side `SELECT` + loop of `INSERT` statements (adds N+1 network roundtrips per batch and widens race windows), or matching constraint names inside `DbError::Server.message` (fragile and forbidden by `CODING_STANDARDS.md`). Rejected both.

### INL-1. Inline transactional projection hooks and typed `PgTx` handle (`Call`)

**Constraint:** Callers like our `BankAccount` service often require strong consistency for a critical read table (`account_balances`) updated in the exact same PostgreSQL commit as `append`, while keeping the core `EventStore` trait unchanged and preventing double-application on idempotent retries (see [specs/postgres-inline-projections/spec.md](specs/postgres-inline-projections/spec.md)).

**Decision:** Define a typed transaction handle `PgTx` and an open async trait `PgInlineProjection`:

```moonbit
pub struct PgTx {
  // private handle wrapping an active moondb/moonpostgres transaction
}

pub(open) trait PgInlineProjection {
  name(Self) -> ProjectionName
  async apply(
    Self,
    tx : PgTx,
    events : ReadOnlyArray[StoredEvent[Payload]],
  ) -> Unit raise EventStoreError
}
```

- `PgTx` exposes typed query/execute helpers accepting PostgreSQL `$1`/`$2` parameterized SQL (automatically escaping JSONB `?`, `?|`, and `?&` operators via `escape_jsonb_operators` while preserving `$n` bind parameters) or a composable `PgQuery` value, plus `PgTx::save_checkpoint(projection, position)` so durable catch-up handlers can also commit read-model rows and `event_progression` atomically in one transaction via `store.with_transaction(...)`.
- Inline projections are registered on `PgEventStore` via immutable configuration/builder (`store.with_inline_projection(proj)`).
- See [Append and inline projection transaction flow](#append-and-inline-projection-transaction-flow) for the exact commit and rollback sequence.

#### Append and inline projection transaction flow

```mermaid
sequenceDiagram
  participant Caller
  participant Store as PgEventStore
  participant PG as PostgreSQL (Single Tx)
  participant Inline as PgInlineProjection
  participant Listener as PgNotificationListener (Dedicated PgConn)

  Caller->>Store: append("account-42", Exact(1), [MoneyDeposited])
  Store->>PG: BEGIN
  Store->>PG: SELECT ... FROM append_events(...) RETURNING seq_id, stream_version
  alt status = ok and non-empty batch
    loop each registered PgInlineProjection in order
      Store->>Inline: apply(tx, recorded_events)
      Inline->>PG: UPDATE banking.account_balances ...
    end
    opt notify_channel configured
      Store->>PG: SELECT pg_notify(channel, compact_json)
    end
    Store->>PG: COMMIT
    PG-->>Listener: 'A' NotificationResponse (post-commit)
    Store-->>Caller: AppendResult(recorded_events)
  else status = idempotent
    Store->>PG: COMMIT
    Store-->>Caller: original AppendResult (inline hooks skipped)
  else inline error or conflict
    Store->>PG: ROLLBACK (pg_notify discarded)
    Store-->>Caller: raise EventStoreError
  end
```

**Failure and recovery behavior:**
- When no inline projections are registered and no outer transaction is active, `append` executes the single PL/pgSQL call directly in autocommit mode (one roundtrip total, including `pg_notify` inside the routine!).
- When one or more inline projections are registered, `append` opens a PostgreSQL transaction, executes `append_events` with `notify_channel = NULL`, invokes each `PgInlineProjection::apply(tx, recorded_events)` in registration order, emits `pg_notify` only if every inline projection succeeds, and commits. If any inline projection raises an error, `ROLLBACK` discards the event insert, all earlier inline writes, and any `pg_notify`.
- On an idempotent retry (`status == 'idempotent'`) or an empty batch, inline projections are skipped completely.

**Alternatives considered:** Running inline projections after `COMMIT` (loses atomicity and creates split-brain read models on crash), or adding a transaction parameter to Phase 1's `EventStore::append` trait (breaks zero-dependency purity and leaks PostgreSQL into `moonrockz/eventing`). Rejected both.

### NOTIF-1. Dedicated-connection `LISTEN`/`NOTIFY` isolation and clean cancellation shutdown (`Owner`)

**Constraint:** Empirical testing established that `moonpostgres`'s `run_statement` discards unexpected `'A'` (`NotificationResponse`) wire frames on regular query connections. Therefore, listening for PostgreSQL notifications MUST use a dedicated `PgConn` that is never multiplexed with query connections or borrowed from `moondb/apool`, and must support clean shutdown via cancellation/timeout (see [specs/postgres-async-coordination/spec.md](specs/postgres-async-coordination/spec.md)).

**Decision:** Encapsulate the listener connection inside a dedicated `PgNotificationListener` type with no public query methods:

```moonbit
pub struct EventNotification {
  // private fields with immutable accessors:
  // stream_id : StreamId
  // stream_type : StreamType?
  // last_global_position : GlobalPosition
  // event_count : BatchSize
}

pub enum NotificationPollResult {
  Received(EventNotification)
  TimedOut
  Closed
}

pub struct PgNotificationListener {
  // private dedicated PgConn (never from apool, never runs queries after LISTEN)
  // private channel : PgChannelName
  // private closed : Bool
}
```

- `PgNotificationListener::connect(conn_config, channel)` opens a fresh standalone `PgConn` directly via `moonpostgres`, issues `LISTEN "<channel>"` once during handshake, and never executes another regular statement on that connection (except `UNLISTEN` / socket close on `close()`).
- Compact notification payload: `{"stream_id":"account-42","stream_type":"account","last_seq_id":42,"event_count":1}` (~90 bytes, far below PostgreSQL's 8000-byte `NOTIFY` limit; no event body is ever sent over `NOTIFY`).
- `PgNotificationListener::next_notification(timeout~ : DurationMillis?) -> NotificationPollResult raise PgListenerError` wraps `moonpostgres`'s `next_notification()` inside `moonbitlang/async` structured timeout/cancellation (`with_timeout` / task cancellation). On timeout it returns `NotificationPollResult::TimedOut`; on explicit `close()` it returns `NotificationPollResult::Closed` and closes the dedicated `PgConn`.
- **Failure and recovery behavior:** `LISTEN`/`NOTIFY` is strictly a low-latency wake-up hint, never the durable event transport. If the listener disconnects, encounters a transient network error, or times out, the caller reconnects the dedicated `PgConn` and runs a `GapAwareCatchUp` poll from `CheckpointStore` so zero committed events are ever missed.

**Alternatives considered:** Checking out a connection from `moondb/apool` to run `LISTEN`, or polling `read_all` continuously on a tight 50ms sleep loop. Rejected pooled `LISTEN` because `moonpostgres` drops `'A'` frames during `run_statement` and pooling would leak `LISTEN` state onto unrelated queries; rejected pure tight polling because it wastes database CPU under idle load while dedicated `LISTEN` + fallback timeout poll gives millisecond latency with near-zero idle overhead.

### GAP-1. Sequence-gap-aware catch-up watermark tracking for `BIGSERIAL` writers (`Call`)

**Constraint:** PostgreSQL `BIGSERIAL` (`seq_id`) allocates sequence values outside transaction commit order. If Transaction A allocates `seq_id = 10` for `"account-42"` and Transaction B commits `seq_id = 11` for `"account-99"` while Transaction A is still running, a naive catch-up projection reading `read_all(after_position = 9)` sees `[11]` and advances `event_progression` to `11`—permanently skipping `10` when Transaction A commits moments later (see [specs/postgres-async-coordination/spec.md](specs/postgres-async-coordination/spec.md)).

**Decision:** Split sequence-gap tracking into a pure four-target state machine (`SequenceGapTracker` in `pkgs/eventing-postgres/sql/`) and a thin PostgreSQL coordinator (`GapAwareCatchUp` in `pkgs/eventing-postgres/`) that wraps Phase 1's `CheckpointStore` and durable `ProjectionHandler`:

- Because `append_events` invokes `PERFORM pg_current_xact_id()` strictly before allocating any `BIGSERIAL` `seq_id` ([APP-1](#app-1-single-roundtrip-atomic-append-expectedversion-and-structured-sqlstate-23505-normalization-owner)), every transaction holding a `seq_id` below a committed higher `seq_id` is guaranteed to hold a real `xid8 < observed_xmax` in the reader snapshot that first sees the higher `seq_id`.
- Each catch-up step queries both the batch of events (`seq_id > last_checkpoint`) AND PostgreSQL's current transaction snapshot bounds (`SELECT pg_snapshot_xmin(pg_current_snapshot())::text, pg_snapshot_xmax(pg_current_snapshot())::text`) in one snapshot-consistent read.
- `SequenceGapTracker` inspects returned `seq_id` values against `expected_next = last_checkpoint + 1`:
  1. **Contiguous prefix:** All leading events where `seq_id == expected_next` are immediately deliverable. `GapAwareCatchUp` passes them to `ProjectionHandler::handle` and advances `event_progression`.
  2. **Gap observed (`first_visible_seq_id > expected_next`):** The tracker records `PendingGap { missing_from: expected_next, observed_at: clock.now(), observed_xmax: snap_xmax }` and pauses delivery before the gap. The checkpoint stays at `expected_next - 1`.
  3. **Gap resolution on subsequent poll (woken by `LISTEN`/`NOTIFY` or timeout):**
     - If `expected_next` is now visible, the gap is filled: deliver contiguously in strict `GlobalPosition` order and clear `PendingGap`.
     - If `expected_next` is still absent AND `current_snap_xmin >= pending_gap.observed_xmax`, every transaction active when the gap was first observed (including the writer that allocated `expected_next`) has **provably** terminated (committed or rolled back). The gap is confirmed permanent (rolled back), so the tracker advances past it and delivers the next contiguous run starting at the first visible `seq_id`.
     - If `expected_next` is still absent AND `current_snap_xmin < pending_gap.observed_xmax`, an older transaction is still active (for example, running a slow inline projection). The tracker **NEVER** skips the gap on elapsed time alone! Instead, it keeps the checkpoint at `expected_next - 1`; once `clock.now() - pending_gap.observed_at >= policy.stall_warning_threshold`, it reports a typed `CatchUpStatus::WaitingForActiveWriters { missing_from, elapsed_ms }` so operators can alert or bound writer lifetime at the database layer via PostgreSQL `statement_timeout` / `idle_in_transaction_session_timeout` without ever silently dropping a committed event.

See [Sequence-gap watermark state transitions](#sequence-gap-watermark-state-transitions) and [Async projection coordination and sequence-gap recovery](#async-projection-coordination-and-sequence-gap-recovery).

#### Sequence-gap watermark state transitions

```mermaid
stateDiagram-v2
  [*] --> Contiguous
  Contiguous --> Contiguous : "seq_id == expected_next (deliver & save checkpoint)"
  Contiguous --> GapObserved : "first_visible > expected_next (record observed_at, observed_xmax)"
  GapObserved --> Contiguous : "missing seq_id commits (deliver in strict order)"
  GapObserved --> GapObserved : "still missing & xmin < observed_xmax (hold checkpoint; warn if elapsed >= stall_warning_threshold)"
  GapObserved --> Contiguous : "xmin >= observed_xmax (transaction completion proven; skip rolled-back gap)"
```

#### Async projection coordination and sequence-gap recovery

```mermaid
flowchart LR
  App["App Writers"] -->|"append + COMMIT"| PG["PostgreSQL"]
  PG -->|"Query Pool (apool)"| Store["PgEventStore / CheckpointStore"]
  PG -.->|"Dedicated PgConn (LISTEN)"| Listener["PgNotificationListener"]
  PG -.->|"Dedicated Session PgConn"| Leader["PgLeaderCoordinator (pg_try_advisory_lock)"]
  Leader -->|"PgLeaderLease"| CatchUp["GapAwareCatchUp"]
  Listener -->|"Wake-up / TimedOut"| CatchUp
  Store -->|"read_all + pg_current_snapshot"| CatchUp
  CatchUp -->|"Contiguous StoredEvent batch"| Handler["Durable ProjectionHandler"]
  Handler -->|"Atomic PgTx or CheckpointStore.save"| Store
```

Note on `EventStore::read_all`: The core `EventStore::read_all` method on `PgEventStore` always returns committed visible rows in strict `seq_id` order without blocking on gaps, preserving 100% compatibility with the Phase 1 `EventStore` Conformance Suite. Gap holding lives explicitly in `GapAwareCatchUp` (and `SequenceGapTracker`), where multi-writer async projections opt into safe watermark progression.

**Alternatives considered:** Acquiring a global table lock on `eventing_events` during every `append` (destroys write concurrency across unrelated streams), or ignoring `BIGSERIAL` gaps altogether (silently drops events under concurrent load). Rejected both.

### LEAD-1. Dedicated-session PostgreSQL advisory lock leader coordination (`Call`)

**Constraint:** When multiple service replicas deploy `AuditSummaryProjection`, running the same checkpointed catch-up loop concurrently on every node causes redundant work and duplicate side effects. PostgreSQL session advisory locks (`pg_try_advisory_lock`) are bound to the database session/connection and auto-release when that session disconnects (see [specs/postgres-async-coordination/spec.md](specs/postgres-async-coordination/spec.md)).

**Decision:** Implement `PgLeaderCoordinator` and typestate `PgLeaderLease` over a **dedicated session `PgConn`** (never checked out from `moondb/apool`):

```moonbit
pub enum LeaseAcquisition {
  Acquired(PgLeaderLease)
  AlreadyHeld
}
```

- `PgLeaderCoordinator::try_acquire(conn_config, lock_key : AdvisoryLockKey) -> LeaseAcquisition raise PgCoordinatorError` opens a dedicated `PgConn` and executes `SELECT pg_try_advisory_lock($1)` with `lock_key`.
  - If PostgreSQL returns `true`, ownership of the dedicated `PgConn` transfers into `PgLeaderLease`.
  - If PostgreSQL returns `false`, the temporary `PgConn` closes immediately and `LeaseAcquisition::AlreadyHeld` is returned.
- `PgLeaderLease` exposes:
  - `lock_key(Self) -> AdvisoryLockKey`
  - `async verify_held(Self) -> Bool` (executes a lightweight `SELECT 1` liveness probe on the dedicated session `PgConn` to detect network drops)
  - `async release(Self) -> Unit raise PgCoordinatorError` (executes `SELECT pg_advisory_unlock($1)` and closes the dedicated `PgConn`)
- **Failure and recovery behavior:** If the leader node crashes or its TCP socket drops, PostgreSQL's session teardown automatically releases the advisory lock, allowing a standby replica calling `try_acquire` to obtain `Acquired(PgLeaderLease)` and resume catch-up cleanly from `event_progression`.

**Alternatives considered:** Using `pg_try_advisory_xact_lock` (releases as soon as a single transaction ends, requiring a long-running idle-in-transaction connection that blocks PostgreSQL `VACUUM`!) or running `pg_try_advisory_lock` on a pooled `apool` connection (returning the connection to the pool keeps the lock held by an arbitrary unrelated caller). Rejected both.

### TEST-1. Real PostgreSQL conformance testing with `testcontainers-postgres`, `test:docker`, and `ci-ok` (`Owner`)

**Constraint:** Every `EventStore` backend must pass the identical Phase 1 `EventStore` Conformance Suite (`CODING_STANDARDS.md` Section 6), Docker tests must not run during `mise run test` or break non-native targets, local runs without Docker must print an explicit skip rather than passing silently, and CI must fail if Docker is unavailable or any PostgreSQL test fails (see [specs/postgres-conformance-testing/spec.md](specs/postgres-conformance-testing/spec.md)).

**Decision:**
1. **Four-target law suite (`tests/postgres-laws/`):** Imports `moonrockz/eventing-postgres/sql` and `moonrockz/expect` to run deterministic QuickCheck laws (explicit seeds, case counts, and size limits) on `wasm`, `wasm-gc`, `js`, and `native` with zero Docker dependency.
2. **Native Docker conformance & acceptance suites (`tests/postgres-conformance/` and `tests/postgres-acceptance/`):**
   - Each declares `// Needs a Docker Engine` and `supported_targets = "native"` in `moon.pkg`.
   - Starts one shared PostgreSQL container per test binary (or isolated schema per test case using unique `PgSchemaName` values such as `test_case_1`, `test_case_2`, ...) via `moonrockz/testcontainers@0.1.0` and `moonrockz/testcontainers-postgres@0.1.0` so all conformance cases execute rapidly with complete schema isolation and automatic Ryuk cleanup.
   - `tests/postgres-conformance/` delegates directly to `tests/event-store-conformance/`'s `run_all_conformance_checks(harness)`.
   - `tests/postgres-acceptance/` runs Gherkin scenarios (`moonrockz/moonspec`) verifying inline projection commit/rollback, idempotent retry skipping inline hooks, dedicated-connection `LISTEN`/`NOTIFY` and clean timeout/cancellation shutdown, concurrent `BIGSERIAL` sequence-gap catch-up (both delayed commit and rolled-back gap), stream archiving, JSONB `?`/`?|`/`?&` queries, and two-session advisory lock leadership failover.
3. **Cross-platform `mise run test:docker` task script:**
   - Add `scripts/test-docker.mbtx` and `.config/mise/tasks/test/docker` invoking `exec moonx scripts/toolchain.mbtx scripts/test-docker.mbtx "$@"`.
   - Discovers packages with `// Needs a Docker Engine` across `moon.work`.
   - Checks Docker Engine availability (`docker info`); if unavailable:
     - When `EVENTING_REQUIRE_DOCKER=true`: prints an error and exits with code `1`.
     - Otherwise: prints an explicit skip message (`SKIP: Docker Engine unavailable ...`) and exits `0` without running or fabricating a pass.
   - When Docker is available: executes `moon test <docker_packages> --target native` and fails if zero packages are discovered or if `moon test` exits non-zero.
   - Add unit tests in `scripts/test-docker.mbtx` verified by `mise run test:scripts`.
4. **CI workflow integration (`.github/workflows/ci.yml`):**
   - Add a `test-docker` job (`runs-on: ubuntu-latest`, `needs: [lint]`, `env: { EVENTING_REQUIRE_DOCKER: 'true' }`, running `mise run test:docker`).
   - Add `test-docker` to `needs` of `ci-ok` so pull requests cannot merge unless real PostgreSQL conformance and acceptance suites pass.

**Alternatives considered:** Running PostgreSQL tests against a mocked SQL client or skipping `test-docker` in `ci-ok`. Rejected mocks because real PostgreSQL `BIGSERIAL` MVCC ordering, `SQLSTATE 23505` race conditions, `JSONB` operator escaping, `LISTEN`/`NOTIFY` wire frames, and advisory lock session teardown can only be verified against a real PostgreSQL engine.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Adding `moonrockz/testcontainers` and `moonrockz/eventing-postgres` to `tests/moon.mod` could accidentally affect `wasm-gc` or `js` checking in `tests/` if a non-native import leaks into a four-target package. | Verify four-target `moon check --deny-warn --target all` and `mise run build` in Task Group 1 (tracer bullet) immediately after wiring `moon.work` and `tests/moon.mod`; isolate all `testcontainers` and driver imports strictly inside `supported_targets = "native"` packages. |
| `moonpostgres` `run_statement` discards unexpected `'A'` (`NotificationResponse`) frames if a listener connection ever executes regular queries. | Make `PgNotificationListener`'s `PgConn` private with no query API and open it outside `moondb/apool`; verify concurrent pool traffic alongside active `LISTEN`/`NOTIFY` in `tests/postgres-acceptance/`. |
| Long-running PostgreSQL transactions (such as slow inline projections) can delay `pg_snapshot_xmin` advancement, holding catch-up behind an active writer. | Never skip a gap while `xmin < observed_xmax` (preserving zero event loss); surface `CatchUpStatus::WaitingForActiveWriters` once `Clock`-measured elapsed time exceeds `GapPolicy.stall_warning_threshold`, and enforce bounded writer duration via PostgreSQL `statement_timeout` and `idle_in_transaction_session_timeout`. |
| Concurrent `NoStream` or `Any` appends on a brand-new stream can race on `eventing_streams` primary key insertion before `FOR UPDATE` locks a row. | Use `INSERT ... ON CONFLICT DO NOTHING` + `SELECT ... FOR UPDATE` inside `append_events` for `Any`, and normalize `DbError::Server { kind: Integrity, sqlstate: Some("23505"), code: None }` cleanly via `Any` retry or deterministic post-conflict stream state inspection (idempotent prefix, duplicate `EventId`, or `ConcurrencyConflict`) without matching error message text; verify both concurrent `NoStream` and `Any` first-append races against real PostgreSQL. |
| `moon info` generates `pkg.generated.mbti` using a module's preferred target; if a package excludes that target, its interface could be skipped by lint. | Keep `pkgs/eventing-postgres/` on `"+native+wasm"` (which includes both `wasm` and `native`) and verify `mise run lint` generates and checks `pkg.generated.mbti` for both `pkgs/eventing-postgres/` and `pkgs/eventing-postgres/sql/`. |
| `windows` CI job runs `moon test --target native` directly without filtering `// Needs a Docker Engine` packages. | Update the `windows` CI job (or `scripts/test.mbtx` invocation on Windows) in Task Group 1 so Windows CI runs `mise run test -- native` (or skips Docker-marked packages cleanly), preventing Windows CI from failing on Linux PostgreSQL containers. |
