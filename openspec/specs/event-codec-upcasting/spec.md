# event-codec-upcasting Specification

## Purpose

Defines bidirectional `EventCodec` serialization decoupled from internal compiler type names and pure `Upcaster` pipelines that upgrade historical event representations on read without rewriting immutable streams.

## Requirements

### Requirement: Explicit bidirectional EventCodec contract
The system SHALL provide an `EventCodec[E]` that encodes a domain event `E` into an explicit `EventType` and `Payload` and decodes an explicit `EventType` and `Payload` back into `E`, without relying on MoonBit internal type names.

#### Scenario: Encoded event round-trips through decode
- **WHEN** an `EventCodec[E]` encodes a domain event `e` and then decodes the resulting `(EventType, Payload)`
- **THEN** decoding succeeds and returns a domain event equal to `e`

#### Scenario: Renamed internal type retains wire compatibility
- **WHEN** a domain type uses an explicit stable `EventType` string such as `"account.opened.v1"`
- **THEN** encoding produces that exact `EventType` regardless of MoonBit package or type names

### Requirement: Typed CodecError failures on invalid wire data
When decoding encounters an unknown `EventType`, an incompatible `Payload` variant, or malformed payload data, `EventCodec[E]` SHALL fail with a typed `CodecError` rather than panicking or aborting.

#### Scenario: Unknown event type fails with typed error
- **WHEN** `decode` receives an `EventType` not recognized by the codec
- **THEN** it raises a typed `CodecError` identifying the unknown `EventType`

#### Scenario: Malformed payload fails with typed error
- **WHEN** `decode` receives a `Payload` missing a required field or holding an invalid domain value
- **THEN** it raises a typed `CodecError` describing the decode failure without aborting

### Requirement: Pure Upcaster transformation and sequential pipeline
The system SHALL provide a pure `Upcaster` abstraction transforming `(EventType, Payload)` pairs into updated `(EventType, Payload)` pairs (or typed errors), with pipeline composition that applies upcasters strictly in registration order.

#### Scenario: Unmatched event passes through unchanged
- **WHEN** an `Upcaster` receives an `(EventType, Payload)` it does not target
- **THEN** it returns the exact input `(EventType, Payload)` unchanged

#### Scenario: Multi-step schema evolution chains in order
- **WHEN** a pipeline composes a `v1 -> v2` upcaster followed by a `v2 -> v3` upcaster and processes a `v1` event
- **THEN** the `v1` event transforms to `v2` and then to `v3` in a single read pass

#### Scenario: Empty upcaster pipeline acts as identity
- **WHEN** an empty `Upcaster` pipeline processes any `(EventType, Payload)`
- **THEN** it returns the input unchanged

### Requirement: Read-time upcasting preserves stored history
When an `Upcaster` pipeline is paired with an `EventCodec[E]` during event loading, the system SHALL apply the pipeline to each loaded `(EventType, Payload)` before decoding into `E` and SHALL NOT mutate persisted events in the event store.

#### Scenario: Historical v1 event decodes as current domain event
- **WHEN** a stream contains a stored `v1` event and is loaded through a pipeline upgrading `v1 -> v2` and a `v2` `EventCodec[E]`
- **THEN** the caller receives the decoded `v2` domain event while a raw read of the store still observes the original `v1` `EventType` and `Payload`
