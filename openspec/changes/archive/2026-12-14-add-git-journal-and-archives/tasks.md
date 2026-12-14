# Tasks

## 1. Prove publication and retry between two clones

Bead: eventing-4ir.1

- [x] 1.1 Register the adapter with portable contracts and native host gates. Verify workspace, dependency, version and publication checks preserve the four-target pure core.
- [x] 1.2 Send one two-event batch from one temporary clone to another through a bare remote. In tests/git-journal-acceptance verify stream order, original identities and unchanged product HEAD, index and files.
- [x] 1.3 Simulate loss of the first publication response. Verify the retry returns one receipt for one published batch and document the local and shared views with this example.

## 2. Protect offline work and shared history

Bead: eventing-4ir.2

- [x] 2.1 Add checked versioned manifests, identities, safe paths, content digests and atomic pending writes. Exercise invalid input boundaries, duplicate identities, interrupted writes and incompatible formats in tests/git-journal-laws and acceptance fixtures.
- [x] 2.2 Implement isolated bootstrap, exact-parent publication, bounded retries and replay decisions. Exercise sibling writes, first publication races, conflicts, valid rebases and lineage changes with two clones.
- [x] 2.3 Add revision scans and per-stream cursors. Test same-length prefix replacement and newly discovered streams. Document cursor invalidation and confirm existing EventStore conformance still passes.

## 3. Seal, verify and restore stream summaries

Bead: eventing-4ir.3

- [x] 3.1 Add portable archive records and policy decisions. Verify deterministic sealing, changed inputs and invalid schema cases on all four targets in tests/stream-archives-laws.
- [x] 3.2 Implement retained-source verification, cache-only eviction and atomic restore. In tests/stream-archives-acceptance interrupt each boundary and check holds, unavailable detail, report mismatch and tail replay.
- [x] 3.3 Document restore and rollback with a runnable example. Check generated interfaces and run the repository strict gate, script tests and OpenSpec validation with existing storage conformance suites.
