# Spec Delta

## REMOVED Requirements

### Requirement: Cross-compiled zero-dependency Scala 3 core and testing artifacts
**Reason**: All Scala-specific code now lives in the dedicated `moonrockz/eventing-scala` repository (native Scala 3 + Kyo) to prevent Maven coordinate (`io.github.moonrockz.eventing`) and ownership collisions.
**Migration**: Use `moonrockz/eventing-scala` for Scala 3 core and testing artifacts, aligned with `moonrockz/eventing` through `contracts/`.

### Requirement: Opaque domain types with smart constructors matching MoonBit validation
**Reason**: Moved to `moonrockz/eventing-scala`.
**Migration**: Cross-runtime primitive validation parity is verified against `contracts/core/v1/primitives.json`.

### Requirement: Immutable Scala 3 enum ADTs, IArray binary payloads, and ordered metadata
**Reason**: Moved to `moonrockz/eventing-scala`.
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: Zero-dependency RFC 8259 JSON and canonical WIRE_VERSION 1 codecs
**Reason**: Moved to `moonrockz/eventing-scala`.
**Migration**: Cross-runtime externally tagged camelCase wire parity is verified against `contracts/wire/v1/vectors.json`.

### Requirement: Pure functional abstractions, Future store traits, and MoonBit behavioral parity
**Reason**: Moved to `moonrockz/eventing-scala` (implemented natively with Kyo).
**Migration**: Use `moonrockz/eventing-scala`.

### Requirement: Given-When-Then BDD specification kit in eventing-testing
**Reason**: Moved to `moonrockz/eventing-scala`.
**Migration**: Use `moonrockz/eventing-scala`.
