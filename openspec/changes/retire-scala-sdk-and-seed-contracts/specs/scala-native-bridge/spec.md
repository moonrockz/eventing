# Spec Delta

## REMOVED Requirements

### Requirement: Private native bridge module preserves pure core and import boundaries
**Reason**: `moonrockz/eventing-scala` is a pure Scala 3 + Kyo runtime and no longer consumes a MoonBit C-ABI bridge (`bindings/native/`). General `bindings/*` privacy and import-direction enforcement remains active in `scripts/validate-packages.mbtx`.
**Migration**: No C-ABI bridge is required; interoperate between runtimes via `contracts/`.

### Requirement: Four-target PostgreSQL wire codecs, native root mappers, and golden wire vectors
**Reason**: `bindings/native/` is retired; its PostgreSQL golden wire vectors are preserved in `contracts/postgres/v1/wire-vectors.json`.
**Migration**: Consume `contracts/postgres/v1/wire-vectors.json` for cross-runtime PostgreSQL wire alignment.

### Requirement: Single unified native library with filtered symbol exports
**Reason**: `bindings/native/` is retired.
**Migration**: Use `moonrockz/eventing-scala` native Scala adapters.

### Requirement: Dedicated single-threaded MoonBit runtime actor with ExternalEventLoop and signal hygiene
**Reason**: `bindings/native/` is retired.
**Migration**: Use `moonrockz/eventing-scala` native Scala adapters.

### Requirement: Per-session zero-upcall event-queue C ABI and bridge error envelopes
**Reason**: `bindings/native/` is retired.
**Migration**: Use `moonrockz/eventing-scala` native Scala adapters.

### Requirement: Unified non-blocking inline projection protocol for SQLite and PostgreSQL
**Reason**: `bindings/native/` is retired.
**Migration**: Use `moonrockz/eventing-scala` native Scala adapters.
