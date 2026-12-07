///|
/// Parse failure raised when constructing a `SnapshotPolicy` with an invalid event interval.
#derive(Eq, Debug)
pub suberror SnapshotPolicyError {
  /// The supplied snapshot interval is zero or negative.
  NonPositiveInterval(interval~ : Int32)
}

///|
#derive(Eq, Debug)
priv enum SnapshotPolicyKind {
  Never
  EveryEvents(Int32)
}

///|
/// Validated policy deciding when `DeciderRunner` persists a new `Snapshot` after an append.
#derive(Eq, Debug)
pub struct SnapshotPolicy {
  priv kind : SnapshotPolicyKind
}

///|
/// Return a `SnapshotPolicy` that never saves snapshots automatically.
pub fn SnapshotPolicy::never() -> SnapshotPolicy {
  SnapshotPolicy::{ kind: Never, }
}

///|
/// Return a `SnapshotPolicy` that saves a snapshot after every successful append (`interval = 1`).
pub fn SnapshotPolicy::always() -> SnapshotPolicy {
  SnapshotPolicy::{ kind: EveryEvents(1), }
}

///|
/// Construct a `SnapshotPolicy` that saves a snapshot whenever at least `interval` events have been
/// recorded since the previous snapshot (or stream start).
///
/// Rejects zero and negative `interval` values with `SnapshotPolicyError::NonPositiveInterval`.
pub fn SnapshotPolicy::every(
  interval : Int32,
) -> SnapshotPolicy raise SnapshotPolicyError {
  if interval <= 0 {
    raise SnapshotPolicyError::NonPositiveInterval(interval~)
  }
  SnapshotPolicy::{ kind: EveryEvents(interval), }
}

///|
/// Return the positive event interval, or `None` when this policy is `SnapshotPolicy::never()`.
pub fn SnapshotPolicy::interval(self : SnapshotPolicy) -> Int32? {
  match self.kind {
    Never => None
    EveryEvents(n) => Some(n)
  }
}

///|
/// Evaluate whether a new snapshot should be persisted at `new_version` given the last loaded
/// `previous_snapshot_version` (`None` when no compatible snapshot was used).
pub fn SnapshotPolicy::should_snapshot(
  self : SnapshotPolicy,
  previous_snapshot_version~ : StreamVersion?,
  new_version~ : StreamVersion,
) -> Bool {
  match self.kind {
    Never => false
    EveryEvents(interval) => {
      let base = match previous_snapshot_version {
        Some(version) => version.to_int64()
        None => 0L
      }
      let current = new_version.to_int64()
      if current <= base {
        false
      } else {
        current - base >= interval.to_int64()
      }
    }
  }
}

///|
/// Pure bidirectional codec mapping folded state `S` to and from a versioned `Snapshot` payload.
///
/// Pairs every encoded snapshot with an explicit `SchemaVersion` so callers and runners can detect
/// schema drift and fall back cleanly to a full stream fold.
pub struct SnapshotCodec[S] {
  priv schema_version : SchemaVersion
  priv encode : (S) -> Payload raise CodecError
  priv decode : (Payload) -> S raise CodecError
}

///|
/// Construct an immutable `SnapshotCodec[S]` for `schema_version` (default `SchemaVersion::first()`).
pub fn[S] SnapshotCodec::SnapshotCodec(
  schema_version~ : SchemaVersion = SchemaVersion::first(),
  encode~ : (S) -> Payload raise CodecError,
  decode~ : (Payload) -> S raise CodecError,
) -> SnapshotCodec[S] {
  SnapshotCodec::{ schema_version, encode, decode, }
}

///|
/// Return the `SchemaVersion` produced and accepted by this `SnapshotCodec`.
pub fn[S] SnapshotCodec::schema_version(
  self : SnapshotCodec[S],
) -> SchemaVersion {
  self.schema_version
}

///|
/// Encode a state value `S` into an isolated `Payload`.
///
/// Deep-copies JSON payloads so later mutation of caller-owned collections cannot alter the
/// serialized snapshot.
pub fn[S] SnapshotCodec::encode(
  self : SnapshotCodec[S],
  state : S,
) -> Payload raise CodecError {
  (self.encode)(state).clone()
}

///|
/// Decode a `Payload` into a state value `S`.
///
/// Deep-copies JSON payloads before invoking the codec so decoding cannot mutate caller-owned
/// collections.
pub fn[S] SnapshotCodec::decode(
  self : SnapshotCodec[S],
  payload : Payload,
) -> S raise CodecError {
  (self.decode)(payload.clone())
}

///|
/// Encode a state value `S` directly into an immutable `Snapshot` carrying this codec's
/// `SchemaVersion`.
pub fn[S] SnapshotCodec::encode_snapshot(
  self : SnapshotCodec[S],
  stream_id~ : StreamId,
  stream_version~ : StreamVersion,
  state~ : S,
  recorded_at~ : Timestamp,
) -> Snapshot raise CodecError {
  let payload = self.encode(state)
  Snapshot(
    stream_id~,
    stream_version~,
    schema_version=self.schema_version,
    payload~,
    recorded_at~,
  )
}

///|
/// Decode `snapshot` if its `SchemaVersion` matches this codec's `SchemaVersion`.
///
/// Returns `None` when `snapshot.schema_version()` differs from this codec's `schema_version()`,
/// signaling callers to fall back to folding from `initial`. Raises `CodecError` when the schema
/// version matches but the payload is malformed or incompatible.
pub fn[S] SnapshotCodec::decode_snapshot(
  self : SnapshotCodec[S],
  snapshot : Snapshot,
) -> S? raise CodecError {
  if snapshot.schema_version() != self.schema_version {
    return None
  }
  Some(self.decode(snapshot.payload()))
}

///|
/// Read-only snapshot source pairing a `SnapshotStore` with a `SnapshotCodec[S]` for Live stream
/// folds and `DeciderRunner` reloads.
pub struct SnapshotSource[S] {
  priv load_fn : async (StreamId) -> Snapshot? raise EventStoreError
  priv codec : SnapshotCodec[S]
}

///|
/// Construct a read-only `SnapshotSource[S]` backed by `store` and `codec`.
pub fn[S, SS : SnapshotStore] SnapshotSource::SnapshotSource(
  store~ : SS,
  codec~ : SnapshotCodec[S],
) -> SnapshotSource[S] {
  SnapshotSource::{ load_fn: stream_id => store.load(stream_id), codec, }
}

///|
/// Return the `SnapshotCodec[S]` associated with this `SnapshotSource`.
pub fn[S] SnapshotSource::codec(self : SnapshotSource[S]) -> SnapshotCodec[S] {
  self.codec
}

///|
async fn[S] SnapshotSource::try_restore(
  self : SnapshotSource[S],
  stream_id : StreamId,
) -> (S, StreamVersion)? raise EventStoreError {
  match (self.load_fn)(stream_id) {
    None => None
    Some(snapshot) => {
      if snapshot.stream_id() != stream_id {
        return None
      }
      let decoded = self.codec.decode_snapshot(snapshot) catch { _ => None }
      match decoded {
        Some(state) => Some((state, snapshot.stream_version()))
        None => None
      }
    }
  }
}

///|
priv struct SnapshotWriter {
  save_fn : async (Snapshot) -> Unit raise EventStoreError
  clock : Clock
}

///|
/// Snapshot read and optional write configuration attached to a `DeciderRunner`.
pub struct SnapshotConfig[S] {
  priv source : SnapshotSource[S]
  priv policy : SnapshotPolicy
  priv writer : SnapshotWriter?
}

///|
/// Construct a `SnapshotConfig[S]` that loads snapshots from `store` and saves new snapshots
/// according to `policy` (default `SnapshotPolicy::never()`) stamped with `clock`.
pub fn[S, SS : SnapshotStore] SnapshotConfig::SnapshotConfig(
  store~ : SS,
  codec~ : SnapshotCodec[S],
  clock~ : Clock,
  policy~ : SnapshotPolicy = SnapshotPolicy::never(),
) -> SnapshotConfig[S] {
  SnapshotConfig::{
    source: SnapshotSource(store~, codec~),
    policy,
    writer: Some(SnapshotWriter::{
      save_fn: snapshot => store.save(snapshot),
      clock,
    }),
  }
}

///|
/// Construct a read-only `SnapshotConfig[S]` that accelerates reloads from existing snapshots in
/// `store` without writing new snapshots.
pub fn[S, SS : SnapshotStore] SnapshotConfig::read_only(
  store~ : SS,
  codec~ : SnapshotCodec[S],
) -> SnapshotConfig[S] {
  SnapshotConfig::{
    source: SnapshotSource(store~, codec~),
    policy: SnapshotPolicy::never(),
    writer: None,
  }
}

///|
/// Return the `SnapshotPolicy` governing automatic snapshot persistence.
pub fn[S] SnapshotConfig::policy(self : SnapshotConfig[S]) -> SnapshotPolicy {
  self.policy
}

///|
/// Return the read-only `SnapshotSource[S]` backing this configuration.
pub fn[S] SnapshotConfig::to_source(
  self : SnapshotConfig[S],
) -> SnapshotSource[S] {
  self.source
}

///|
async fn[S] SnapshotConfig::maybe_save(
  self : SnapshotConfig[S],
  stream_id : StreamId,
  previous_snapshot_version : StreamVersion?,
  new_version : StreamVersion,
  state : S,
) -> Unit raise EventStoreError {
  guard self.writer is Some(writer) else { return }
  guard self.policy.should_snapshot(previous_snapshot_version~, new_version~) else {
    return
  }
  let snapshot = self.source.codec.encode_snapshot(
    stream_id~,
    stream_version=new_version,
    state~,
    recorded_at=writer.clock.now(),
  ) catch {
    err => raise EventStoreError::CodecError(err)
  }
  (writer.save_fn)(snapshot)
}
