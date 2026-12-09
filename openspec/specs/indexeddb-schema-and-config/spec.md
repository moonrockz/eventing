# indexeddb-schema-and-config Specification

## Purpose

Defines the pure four-target configuration, validated domain types, lossless 64-bit `Int64` IndexedDB key encoding, externally tagged record DTOs, open-time schema and drift guards, pure synchronous transaction state machine (`IdbTransactionProgram`), and pluggable `IdbBackend` port for `moonrockz/eventing-indexeddb/core`.

## Requirements

### Requirement: Validated IndexedDB configuration and schema domain types
The system SHALL parse database names (`IndexedDbName`), projection object store names (`ObjectStoreName`), schema versions (`IndexedDbSchemaVersion`, `1..=9_007_199_254_740_991`), broadcast channel names (`BroadcastChannelName`), durability modes (`IdbDurability`), and `IndexedDbConfig` (with explicit `Clock`) via smart constructors, raising typed `IndexedDbConfigError` values on invalid inputs.

#### Scenario: Smart constructors enforce bounds and reject reserved or duplicate store names
- **WHEN** a caller constructs `IndexedDbName("")`, `ObjectStoreName("eventing_events")`, `IndexedDbSchemaVersion(0)`, `IndexedDbSchemaVersion(9_007_199_254_740_992L)`, or an `IndexedDbConfig` registering `"account_balances"` twice
- **THEN** construction raises typed `IndexedDbConfigError` variants (`EmptyName`, `ControlCharacter`, `ReservedStoreName`, `InvalidSchemaVersion`, `DuplicateStoreName`) across all four targets

#### Scenario: Valid configuration defaults durability and carries an explicit Clock
- **WHEN** a caller builds `IndexedDbConfig(database~, clock~)` without overriding optional fields
- **THEN** `IndexedDbConfig` uses `IndexedDbSchemaVersion(1)`, `IdbDurability::Strict`, zero custom projection stores, no broadcast channel, and the supplied `Clock`

### Requirement: Lossless 64-bit Int64 IndexedDB key encoding
The system SHALL encode non-negative `Int64` coordinates (`GlobalPosition` and `StreamVersion`) into fixed 8-byte unsigned big-endian `Bytes` keys (`encode_int64_key` / `decode_int64_key`) so IndexedDB unsigned byte-order comparisons preserve exact 64-bit ordering beyond JS `Number.MAX_SAFE_INTEGER`.

#### Scenario: Encoded 64-bit keys preserve strict monotonic order beyond 2^53 - 1
- **WHEN** `encode_int64_key` encodes `1L`, `9_007_199_254_740_992L`, `9_007_199_254_740_993L`, and `9_223_372_036_854_775_807L`
- **THEN** unsigned byte comparison orders all four keys identically to `Int64` ordering and `decode_int64_key` round-trips every value losslessly

#### Scenario: Decoding malformed key byte lengths or negative sign bits fails cleanly
- **WHEN** `decode_int64_key` receives `Bytes` whose length is not 8 or whose top bit (`0x80`) is set
- **THEN** decoding raises a typed `IndexedDbCodecError` without panicking

### Requirement: Externally tagged record wire DTOs and full metadata fidelity
The system SHALL encode persisted event, snapshot, and projection payloads using externally tagged wire variants (`{"json": ...}` and `{"binary": ...}`) and decimal-string `Int64` fields, preserving `StreamVersion`, `GlobalPosition`, `SchemaVersion`, `Timestamp`, optional `StreamType`, `EventMetadata` (including `custom`), and exact binary bytes losslessly.

#### Scenario: Event and snapshot records round-trip JSON and Binary payloads with full metadata
- **WHEN** a `StoredEvent[Payload]` or `Snapshot[Payload]` carrying `Payload::Json` or `Payload::Binary` (with `0x00` and `0xFF` bytes) and `EventMetadata` (`correlation_id`, `causation_id`, `custom`) is encoded to a record DTO and decoded back
- **THEN** every field equals the original domain value without precision loss or mutation

### Requirement: Schema bootstrap, upgrade-time format guard, and open-error taxonomy
When opening an IndexedDB database, the system SHALL verify `schema_format_version <= 1` inside `onupgradeneeded` (aborting the upgrade before creating or modifying stores if `> 1`) and on read-only open, SHALL verify all eventing and declared projection stores exist in `objectStoreNames`, and SHALL report open faults with typed `IndexedDbOpenError` variants.

#### Scenario: Opening a newer unsupported internal schema version aborts without modifying stores
- **WHEN** a database records `schema_format_version = 2` and a caller opens it with a higher `IndexedDbSchemaVersion`
- **THEN** the upgrade transaction aborts without creating or altering any store and opening raises `IndexedDbOpenError::UnsupportedSchemaVersion(found=2, max_supported=1)`

#### Scenario: Open-time schema drift and browser lifecycle errors map to typed variants
- **WHEN** opening fails due to missing `indexedDB`, a lower requested version (`VersionError`), a blocked upgrade (`onblocked`), an undeclared new projection store without a schema version bump, or a non-eventing database lacking eventing stores
- **THEN** opening raises `Unavailable`, `VersionTooLow`, `Blocked`, `MissingProjectionStore`, `MissingEventingStores`, `UpgradeAborted`, or `StorageError` respectively without leaking raw JS exceptions

### Requirement: Four-target core isolation, pure transaction program, and pluggable IdbBackend
The `moonrockz/eventing-indexeddb/core` package SHALL implement the event, checkpoint, and snapshot store algorithms as a pure synchronous `IdbTransactionProgram` interpreted by an open `IdbBackend` port and deterministic `InMemoryIdbBackend`, SHALL pass tests on all four targets, and SHALL keep `pkgs/eventing/moon.mod` untouched with zero external dependencies.

#### Scenario: Pure core and in-memory conformance pass on all four targets
- **WHEN** `mise run test` runs on `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** `pkgs/eventing-indexeddb/core`, `tests/indexeddb-laws`, and `tests/indexeddb-conformance` compile and pass on every target with zero warnings
