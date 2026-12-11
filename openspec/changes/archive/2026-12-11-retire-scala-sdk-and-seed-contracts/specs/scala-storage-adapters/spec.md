# Spec Delta

## REMOVED Requirements

### Requirement: Native runtime session dispatch and resource safety
**Reason**: `sdks/scala/` and `bindings/native/` are retired from `moonrockz/eventing`; all Scala storage adapters now live in `moonrockz/eventing-scala`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: JVM native library loading and shared-owner Cleaner safety
**Reason**: Retired with `sdks/scala/` and `bindings/native/`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: IndexedDB Scala.js adapter backed by the JS bridge
**Reason**: Retired from `moonrockz/eventing`; Scala storage adapters live in `moonrockz/eventing-scala`.
**Migration**: Use `moonrockz/eventing-scala` (or `@moonrockz/eventing-indexeddb` from `sdks/ts/` for TypeScript/JS).

### Requirement: JSONL Scala adapter across Scala.js Node.js, JVM, and Scala Native
**Reason**: Retired from `moonrockz/eventing`; `moonrockz/eventing-scala` implements a native cross-platform JSONL adapter aligned through `contracts/jsonl/v1/`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: SQLite Scala adapter across Scala.js Node.js, JVM, and Scala Native
**Reason**: Retired from `moonrockz/eventing`; `moonrockz/eventing-scala` owns Scala SQLite support aligned through `contracts/sqlite/v1/`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: PostgreSQL Scala adapter for JVM and Scala Native
**Reason**: Retired from `moonrockz/eventing`; `moonrockz/eventing-scala` owns Scala PostgreSQL support aligned through `contracts/postgres/v1/`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: Fail-closed Clock.custom writes across all durable Scala adapters
**Reason**: Retired from `moonrockz/eventing`; Scala adapter behavior is owned by `moonrockz/eventing-scala`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: Shared cross-platform Scala EventStore conformance suite
**Reason**: Retired from `moonrockz/eventing`; `moonrockz/eventing-scala` maintains `eventing-conformance`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: Lockstep workspace versioning and mise Scala automation
**Reason**: `moonrockz/eventing` no longer builds or versions Scala modules.
**Migration**: Release and version Scala artifacts in `moonrockz/eventing-scala`.

### Requirement: CI verification, four-platform native smoke tests, and gated Maven release
**Reason**: `moonrockz/eventing` no longer publishes Maven Central artifacts (`io.github.moonrockz.eventing`).
**Migration**: CI and Maven Central releases run in `moonrockz/eventing-scala`.
