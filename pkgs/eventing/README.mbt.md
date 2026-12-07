# moonrockz/eventing

Pure functional Event Sourcing primitives for MoonBit: Deciders, Views, Reactors, event streams,
optimistic concurrency, codecs, upcasters, projections, snapshots, an in-memory store, and a BDD
specification kit.

This module has zero external dependencies (MoonBit core only) and builds and tests on all four
targets (`wasm`, `wasm-gc`, `js`, and `native`).

> **Status:** `0.0.0` unpublished workspace scaffold. Implementation begins in Phase 1.

## Quick check

```mbt check
///|
test "module reports a non-empty version" {
  assert_true(@eventing.version().length() > 0)
}
```
