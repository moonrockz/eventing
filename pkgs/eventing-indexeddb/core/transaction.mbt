///|
/// Secondary index name on `eventing_events` for unique `(stream_id, stream_version_key)`.
pub let by_stream_version_index : String = "by_stream_version"

///|
/// Secondary index name on `eventing_events` for unique `event_id`.
pub let by_event_id_index : String = "by_event_id"

///|
/// Secondary index name on `eventing_events` for `(stream_type, global_pos_key)`.
pub let by_stream_type_pos_index : String = "by_stream_type_pos"

///|
/// Transaction mode passed to `IdbBackend::run_tx`.
#derive(Eq, Debug)
pub(all) enum IdbTxMode {
  ReadOnly
  ReadWrite(IdbDurability)
}

///|
/// Cursor iteration direction matching IndexedDB `next` and `prev`.
#derive(Eq, Debug)
pub(all) enum IdbCursorDirection {
  Next
  Prev
}

///|
/// Typed IndexedDB key value used in `Get`, `GetByIndex`, `ReadCursor`, `Put`, and `Delete`.
#derive(Eq, Debug)
pub(all) enum IdbTxKey {
  Str(String)
  Bin(Bytes)
  StrBin(String, Bytes)
}

///|
/// Compares two `IdbTxKey` values using W3C IndexedDB key ordering:
/// string keys < binary keys < array keys; strings by UTF-16 code units; binary keys unsigned lexicographically.
pub impl Compare for IdbTxKey with fn compare(self, other) {
  match (self, other) {
    (Str(a), Str(b)) => a.compare(b)
    (Bin(a), Bin(b)) => compare_key_bytes(a, b)
    (StrBin(sa, ba), StrBin(sb, bb)) => {
      let c = sa.compare(sb)
      if c != 0 {
        c
      } else {
        compare_key_bytes(ba, bb)
      }
    }
    (Str(_), Bin(_)) | (Str(_), StrBin(_, _)) | (Bin(_), StrBin(_, _)) => -1
    (Bin(_), Str(_)) | (StrBin(_, _), Str(_)) | (StrBin(_, _), Bin(_)) => 1
  }
}

///|
/// Typed IndexedDB key range matching `IDBKeyRange`.
#derive(Eq, Debug)
pub(all) enum IdbKeyRange {
  All
  Only(IdbTxKey)
  LowerBound(key~ : IdbTxKey, open~ : Bool)
  UpperBound(key~ : IdbTxKey, open~ : Bool)
  Bound(
    lower~ : IdbTxKey,
    upper~ : IdbTxKey,
    lower_open~ : Bool,
    upper_open~ : Bool,
  )
}

///|
/// Returns whether `key` falls within this `IdbKeyRange` under IndexedDB key ordering.
pub fn IdbKeyRange::contains(self : IdbKeyRange, key : IdbTxKey) -> Bool {
  match self {
    All => true
    Only(target) => key == target
    LowerBound(key=lower, open~) => {
      let c = Compare::compare(key, lower)
      if open {
        c > 0
      } else {
        c >= 0
      }
    }
    UpperBound(key=upper, open~) => {
      let c = Compare::compare(key, upper)
      if open {
        c < 0
      } else {
        c <= 0
      }
    }
    Bound(lower~, upper~, lower_open~, upper_open~) => {
      let cl = Compare::compare(key, lower)
      let cu = Compare::compare(key, upper)
      let ok_lower = if lower_open { cl > 0 } else { cl >= 0 }
      let ok_upper = if upper_open { cu < 0 } else { cu <= 0 }
      ok_lower && ok_upper
    }
  }
}

///|
/// Typed record persisted inside an IndexedDB object store.
#derive(Eq, Debug)
pub(all) enum IdbRecord {
  Event(IdbEventRecord)
  Checkpoint(IdbCheckpointRecord)
  Snapshot(IdbSnapshotRecord)
  Projection(IdbProjectionValue)
  SchemaMeta(Int32)
}

///|
/// Single primitive IndexedDB request submitted inside an active transaction step.
///
/// This low-level storage-port request type intentionally carries internal IndexedDB store and
/// index names as `String` so internal stores (`eventing_events`, `eventing_meta`, etc.) and
/// user projection stores share one uniform transaction wire representation; public store APIs
/// validate user store names through `ObjectStoreName`.
#derive(Eq, Debug)
pub(all) enum IdbTxRequest {
  Get(store~ : String, key~ : IdbTxKey)
  GetByIndex(store~ : String, index~ : String, key~ : IdbTxKey)
  ReadCursor(
    store~ : String,
    index~ : String?,
    range~ : IdbKeyRange,
    direction~ : IdbCursorDirection,
    limit~ : Int32?,
  )
  Put(store~ : String, key~ : IdbTxKey?, value~ : IdbRecord)
  Delete(store~ : String, key~ : IdbTxKey)
}

///|
/// Response matching one `IdbTxRequest` in order.
#derive(Eq, Debug)
pub(all) enum IdbTxResponse {
  Record(IdbRecord?)
  Records(ReadOnlyArray[IdbRecord])
  Written
}

///|
/// Pure synchronous state-machine step for an IndexedDB transaction.
///
/// Continuations never `raise`; errors are returned explicitly via `Abort(err)` so
/// `BrowserIdbBackend` can safely drive steps from JS `IDBRequest.onsuccess` callbacks
/// without any `await` or cross-FFI exception unwinding.
pub(all) enum IdbTxStep {
  Batch(
    requests~ : ReadOnlyArray[IdbTxRequest],
    next~ : (ReadOnlyArray[IdbTxResponse]) -> IdbTxStep,
  )
  Complete
  Abort(@eventing.EventStoreError)
}

///|
/// Low-level IndexedDB transaction interpreter port shared by `InMemoryIdbBackend` (4 targets)
/// and `BrowserIdbBackend` (`js`).
pub(open) trait IdbBackend {
  /// Execute one pure synchronous `IdbTxStep` program atomically inside a single transaction
  /// scoped to `stores` with `mode`.
  async fn run_tx(
    Self,
    stores~ : ReadOnlyArray[String],
    mode~ : IdbTxMode,
    start~ : () -> IdbTxStep,
  ) -> Unit raise @eventing.EventStoreError

  /// Return whether this backend handle is closed.
  fn is_closed(Self) -> Bool

  /// Return the reason this backend transitioned to closed, or `None` while open.
  fn close_reason(Self) -> IndexedDbCloseReason?

  /// Close this backend idempotently with `IndexedDbCloseReason::Explicit`.
  fn close(Self) -> Unit
}
