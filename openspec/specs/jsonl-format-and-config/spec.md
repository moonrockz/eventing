# jsonl-format-and-config Specification

## Purpose

Defines the pure four-target JSONL wire format (with externally tagged JSON unions, lossless 64-bit integer numbers, and multi-event batch framing), cross-platform safe filename encoding, torn-tail vs. mid-file corruption classification, validated JSONL store configuration types, and the open four-target filesystem port.

## Requirements

### Requirement: Validated JSONL store configuration
When a caller constructs a JSONL store configuration, the system SHALL require a validated storage root directory path, an explicit `Clock`, and an explicit storage layout (`SingleLog` or `PerStream`), and SHALL bound lock timeout and stale lock TTL values through smart constructors that raise typed configuration errors on invalid input.

#### Scenario: Empty or malformed root directory path is rejected
- **WHEN** a caller constructs a storage root directory from an empty string, a string with leading or trailing whitespace, or a string containing an ASCII control character
- **THEN** construction fails with a typed configuration error naming the violated path rule

#### Scenario: Out-of-range lock timeout or stale lock TTL is rejected
- **WHEN** a caller constructs a lock timeout below `0` milliseconds or above `3_600_000` milliseconds, or constructs a stale lock TTL below `1_000` milliseconds or above `3_600_000` milliseconds
- **THEN** construction fails with a typed configuration error naming the invalid duration value

#### Scenario: Explicit layout selection is required
- **WHEN** a caller builds a JSONL store configuration for a storage root directory
- **THEN** the caller must explicitly select either `SingleLog` or `PerStream`, with no silent layout fallback

### Requirement: Externally tagged JSONL event and snapshot wire format
The JSONL format layer SHALL encode and decode event lines, snapshots, checkpoints, and store manifests across all four targets (`wasm`, `wasm-gc`, `js`, `native`) using externally tagged `Payload` JSON unions, single-line UTF-8 `\n` framing, and lossless 64-bit integer numbers without external JSONL dependencies.

#### Scenario: JSON and binary payloads round-trip losslessly as externally tagged unions
- **WHEN** an event or snapshot carrying `Payload::Json` (including strings containing `U+0000`, newlines, or Unicode) or `Payload::Binary` (including arbitrary byte values and a validated `ContentType`) is encoded to JSONL and decoded back
- **THEN** the encoded JSON uses `"payload":{"json":...}` or `"payload":{"binary":{"content_type":...,"data_base64":...}}`, contains no unescaped newline characters, and decodes to an identical domain value

#### Scenario: Ambiguous or empty externally tagged payload union is rejected
- **WHEN** the decoder receives a record whose `payload` object is empty, carries an unknown variant key, or contains both `"json"` and `"binary"` keys
- **THEN** decoding fails with a typed format error rather than accepting an invalid union

#### Scenario: Full 64-bit integer coordinates round-trip without precision loss
- **WHEN** an event record carries `GlobalPosition`, `StreamVersion`, or `Timestamp` values above `2^53 - 1` up to `Int64::MAX_VALUE`
- **THEN** encoding emits exact JSON integer tokens and decoding restores the exact `Int64` values with zero floating-point rounding loss

#### Scenario: Optional empty metadata and single-event batch fields are omitted
- **WHEN** an event with empty `EventMetadata`, `stream_type = None`, and batch size `1` is encoded
- **THEN** the emitted JSON line omits `metadata`, `stream_type`, and `batch` fields, and decodes back with empty metadata and `None` stream type

### Requirement: Multi-event batch framing and torn-tail classification
When a batch contains more than one event, the JSONL format layer SHALL attach a grouped `"batch":{"index":<i>,"size":<n>}` object to each record in the batch, and the pure log scanner SHALL classify raw file bytes into either a complete valid log, a recoverable `TornTail` at the end of file, or a fatal `MidFileCorruption`.

#### Scenario: Incomplete trailing line at EOF is classified as TornTail
- **WHEN** a log file contains valid `\n`-terminated event lines followed by a truncated trailing line (missing `\n`, invalid UTF-8, or truncated JSON) at EOF
- **THEN** the scanner classifies the file as `TornTail` reporting the exact byte offset immediately after the last committed batch

#### Scenario: Incomplete multi-event batch at EOF is classified as TornTail
- **WHEN** a log file ends after writing `batch: {"index": 0, "size": 2}` without the matching `batch: {"index": 1, "size": 2}` record at EOF
- **THEN** the scanner classifies the trailing incomplete batch as `TornTail` with `valid_prefix_bytes` pointing before `index: 0` so partial batches are never exposed as committed

#### Scenario: Corrupt line followed by subsequent lines is classified as MidFileCorruption
- **WHEN** a log file contains a malformed line or invalid record followed by additional bytes or valid lines
- **THEN** the scanner classifies the file as `MidFileCorruption` rather than `TornTail` so committed history is never silently dropped

### Requirement: Cross-platform collision-free filename stem encoding
The JSONL format layer SHALL map any validated `StreamId` or `ProjectionName` deterministically into an ASCII cross-platform safe filename stem (`SafeFileStem`) in `<slug>--<16-hex-hash>` form that avoids path separators, illegal Windows/macOS/Linux characters, Windows reserved device names, case-insensitive collisions, and excessive path lengths.

#### Scenario: Unsafe characters and Windows reserved names produce valid stems
- **WHEN** `SafeFileStem` encodes identifiers such as `"session/Agent:42"`, `"../CON"`, `"a*b?c<d>e|f"`, or a 256-character Unicode string
- **THEN** every produced stem contains only lowercase ASCII letters, digits, hyphens, and underscores, is at most 66 ASCII characters long, and never matches a bare Windows reserved device name

#### Scenario: Case-only identifier differences never collide on case-insensitive filesystems
- **WHEN** `SafeFileStem` encodes `"Session-A"` and `"session-a"`
- **THEN** the two stems produce distinct 16-hex hash suffixes so their files never collide on macOS APFS or Windows NTFS

### Requirement: Four-target open filesystem port and in-memory test backend
The `pkgs/eventing-jsonl/core` package SHALL compile and test on all four targets (`wasm`, `wasm-gc`, `js`, `native`) with zero external dependencies beyond `moonrockz/eventing` and MoonBit core, SHALL define an open `JsonlFileSystem` trait abstracting directory creation, sizing, range reads, atomic appends, prefix repair, atomic file replacement, file listing, and scoped locking, and SHALL provide a deterministic `InMemoryFileSystem` supporting simulated torn tails and corruption.

#### Scenario: Pure core builds and passes tests on all four targets including wasm-gc
- **WHEN** the workspace checks and tests `pkgs/eventing-jsonl/core` across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** every target compiles with zero warnings, depends only on `moonrockz/eventing` and MoonBit core, and executes non-zero tests
