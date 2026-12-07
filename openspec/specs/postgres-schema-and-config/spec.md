# postgres-schema-and-config Specification

## Purpose

Defines the validated PostgreSQL configuration primitives, idempotent Marten-inspired schema DDL generation and bootstrap, JSONB operator escaping, and strict target isolation rules for `moonrockz/eventing-postgres`.

## Requirements

### Requirement: Validated PostgreSQL configuration primitives
When callers supply PostgreSQL schema names, table prefixes, notification channel names, pool bounds, advisory lock keys, or connection settings, the system SHALL parse each value into an immutable domain type via a smart constructor and SHALL raise a typed parse error on invalid input.

#### Scenario: Unsafe or invalid SQL identifier is rejected
- **WHEN** a caller constructs a `PgSchemaName`, `TablePrefix`, or `PgChannelName` from an empty string, a string exceeding 63 bytes, or text containing quotes, spaces, semicolons, or ASCII control characters
- **THEN** the smart constructor raises a typed parse error naming the input and violated identifier rule

#### Scenario: Invalid pool or timeout bounds are rejected
- **WHEN** a caller constructs pool or timeout configuration with a zero or negative connection limit, a minimum exceeding the maximum, or a negative timeout duration
- **THEN** the smart constructor raises a typed parse error and prevents construction of an invalid configuration

#### Scenario: Valid PostgreSQL configuration preserves immutability
- **WHEN** a caller constructs a `PgStoreConfig` from validated primitives
- **THEN** all fields remain private behind immutable accessors and every builder method returns a new `PgStoreConfig` without mutating the original value

### Requirement: Idempotent Marten-inspired PostgreSQL schema bootstrap
When schema initialization runs against a PostgreSQL database, the system SHALL idempotently create the configured schema, streams table, events table with `BIGSERIAL` primary key and `UNIQUE (stream_id, stream_version)`, checkpoints table, snapshots table, supporting indexes, and atomic append routine without losing existing data.

#### Scenario: Schema bootstrap succeeds on an empty database
- **WHEN** schema initialization runs against a fresh PostgreSQL database for a configured `PgSchemaName`
- **THEN** all required tables, constraints, indexes, and the atomic append routine exist and accept appends, reads, checkpoints, and snapshots immediately

#### Scenario: Repeated schema bootstrap is idempotent
- **WHEN** schema initialization runs a second time on a database that already contains recorded streams, events, checkpoints, and snapshots
- **THEN** initialization succeeds without error and all existing rows remain intact

#### Scenario: Events and snapshots enforce mutually exclusive payload columns
- **WHEN** a row is inserted into the events or snapshots table
- **THEN** database check constraints accept only valid `payload_kind` combinations (`'jsonb'` with non-null JSONB `data`, `'json_raw'` with non-null `data_binary` and null `content_type` for JSON values containing `\u0000`, or `'binary'` with non-null `data_binary` and `content_type`) and reject inconsistent rows

### Requirement: JSONB operator escaping for moonpostgres query translation
When SQL text using PostgreSQL positional parameters (`$1`, `$2`, ...) and JSONB existence operators (`?`, `?|`, `?&`) is prepared for `moonpostgres`, the system SHALL escape unquoted JSONB operators as `??`, `??|`, and `??&` while preserving positional parameter placeholders, string literals, and dollar-quoted blocks verbatim, and SHALL provide a typed query builder separating SQL fragments from bind parameters.

#### Scenario: Unquoted JSONB existence operators are escaped
- **WHEN** a SQL predicate contains `metadata ? 'tenant'` or `data ?| array['a','b']` or `data ?& array['a','b']`
- **THEN** the prepared SQL emits `metadata ?? 'tenant'`, `data ??| array['a','b']`, and `data ??& array['a','b']`

#### Scenario: Positional parameter placeholders and JSONB operators coexist safely
- **WHEN** a parameterized SQL statement such as `UPDATE account_balances SET balance = $1 WHERE metadata ? $2` is prepared
- **THEN** `$1` and `$2` remain intact as bind parameter placeholders while only the JSONB `?` operator is escaped to `??`

#### Scenario: Question marks inside quoted literals remain unchanged
- **WHEN** a SQL statement contains `'is valid?'` or `$$why?$$`
- **THEN** the question marks inside the single-quoted and dollar-quoted literals remain single `?` characters

### Requirement: Strict target isolation and zero-dependency core preservation
The `moonrockz/eventing-postgres` module SHALL isolate all packages importing `moonpostgres`, `moondb/apool`, or `moonbitlang/async` behind `supported_targets = "+native+wasm"`, SHALL keep `wasm-gc` free of `moondb/apool` and `moonbitlang/async`, and SHALL add zero dependencies to `moonrockz/eventing`.

#### Scenario: Workspace builds and tests all four targets without wasm-gc breakage
- **WHEN** the workspace runs `moon check --deny-warn --target all`, `mise run build`, and `mise run test`
- **THEN** `moonrockz/eventing` compiles and passes tests on `wasm`, `wasm-gc`, `js`, and `native`, pure `eventing-postgres` SQL/config packages compile on all four targets, and driver packages compile on `native` and `wasm` without pulling `moondb/apool` into `wasm-gc`
