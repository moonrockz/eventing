///|
/// Mutable state snapshot of an in-memory IndexedDB database (cloned on `readwrite` transactions
/// to provide exact rollback semantics on `IdbTxStep::Abort` or unique-index violations).
priv struct InMemoryDbState {
  schema_format_version : Int32
  events : Array[IdbEventRecord]
  checkpoints : Map[String, IdbCheckpointRecord]
  snapshots : Map[String, IdbSnapshotRecord]
  projections : Map[String, Map[String, IdbProjectionValue]]
}

///|
fn clone_event_record(rec : IdbEventRecord) -> IdbEventRecord {
  let payload = match rec.payload {
    IdbPayloadDto::Json(s) => IdbPayloadDto::Json(s)
    IdbPayloadDto::Binary(content_type~, bytes~) =>
      IdbPayloadDto::Binary(content_type~, bytes=clone_bytes(bytes))
  }
  {
    global_pos_key: clone_bytes(rec.global_pos_key),
    global_position: rec.global_position,
    stream_id: rec.stream_id,
    stream_type: rec.stream_type,
    stream_version_key: clone_bytes(rec.stream_version_key),
    stream_version: rec.stream_version,
    event_id: rec.event_id,
    event_type: rec.event_type,
    schema_version: rec.schema_version,
    recorded_at: rec.recorded_at,
    metadata: rec.metadata,
    payload,
  }
}

///|
fn clone_snapshot_record(rec : IdbSnapshotRecord) -> IdbSnapshotRecord {
  let payload = match rec.payload {
    IdbPayloadDto::Json(s) => IdbPayloadDto::Json(s)
    IdbPayloadDto::Binary(content_type~, bytes~) =>
      IdbPayloadDto::Binary(content_type~, bytes=clone_bytes(bytes))
  }
  {
    stream_version: rec.stream_version,
    schema_version: rec.schema_version,
    recorded_at: rec.recorded_at,
    payload,
  }
}

///|
fn InMemoryDbState::clone(self : InMemoryDbState) -> InMemoryDbState {
  let events : Array[IdbEventRecord] = []
  for ev in self.events {
    events.push(clone_event_record(ev))
  }
  let checkpoints : Map[String, IdbCheckpointRecord] = Map([])
  for k, v in self.checkpoints {
    checkpoints[k] = v
  }
  let snapshots : Map[String, IdbSnapshotRecord] = Map([])
  for k, v in self.snapshots {
    snapshots[k] = clone_snapshot_record(v)
  }
  let projections : Map[String, Map[String, IdbProjectionValue]] = Map([])
  for store_name, table in self.projections {
    let copied : Map[String, IdbProjectionValue] = Map([])
    for k, v in table {
      copied[k] = v.clone()
    }
    projections[store_name] = copied
  }
  {
    schema_format_version: self.schema_format_version,
    events,
    checkpoints,
    snapshots,
    projections,
  }
}

///|
/// Pure four-target in-memory `IdbBackend` interpreting `IdbTxStep` programs identically
/// to `BrowserIdbBackend`, including IndexedDB key ordering, unique indexes, and atomic rollback.
pub struct InMemoryIdbBackend {
  priv mut state : InMemoryDbState
  priv declared_stores : Map[String, Bool]
  priv mut close_reason_val : IndexedDbCloseReason?
}

///|
/// Opens a fresh `InMemoryIdbBackend` initialized with internal stores and `config.projection_stores()`.
pub fn InMemoryIdbBackend::open(config : IndexedDbConfig) -> InMemoryIdbBackend {
  let declared_stores : Map[String, Bool] = Map([
    (meta_store_name, true),
    (events_store_name, true),
    (checkpoints_store_name, true),
    (snapshots_store_name, true),
  ])
  let projections : Map[String, Map[String, IdbProjectionValue]] = Map([])
  for spec in config.projection_stores() {
    let name = spec.name().as_string()
    declared_stores[name] = true
    projections[name] = Map([])
  }
  {
    state: {
      schema_format_version: current_schema_format_version,
      events: [],
      checkpoints: Map([]),
      snapshots: Map([]),
      projections,
    },
    declared_stores,
    close_reason_val: None,
  }
}

///|
/// Simulates a `versionchange` or `abnormal` close transition in tests.
pub fn InMemoryIdbBackend::close_with_reason(
  self : InMemoryIdbBackend,
  reason : IndexedDbCloseReason,
) -> Unit {
  if self.close_reason_val is None {
    self.close_reason_val = Some(reason)
  }
}

///|
/// Returns the internal schema format version stored in `eventing_meta`.
pub fn InMemoryIdbBackend::schema_format_version(
  self : InMemoryIdbBackend,
) -> Int32 {
  self.state.schema_format_version
}

///|
fn check_store_in_scope(
  scope : Map[String, Bool],
  store : String,
) -> Unit raise @eventing.EventStoreError {
  if !scope.contains(store) {
    raise @eventing.EventStoreError::StorageError(
      reason="object store '\{store}' is not in transaction scope",
    )
  }
}

///|
fn exec_single_request(
  db : InMemoryDbState,
  scope : Map[String, Bool],
  writable : Bool,
  req : IdbTxRequest,
) -> IdbTxResponse raise @eventing.EventStoreError {
  match req {
    IdbTxRequest::Get(store~, key~) => {
      check_store_in_scope(scope, store)
      if store == meta_store_name {
        match key {
          IdbTxKey::Str("schema") =>
            IdbTxResponse::Record(
              Some(IdbRecord::SchemaMeta(db.schema_format_version)),
            )
          _ => IdbTxResponse::Record(None)
        }
      } else if store == events_store_name {
        match key {
          IdbTxKey::Bin(k) => {
            for ev in db.events {
              if ev.global_pos_key == k {
                return IdbTxResponse::Record(
                  Some(IdbRecord::Event(clone_event_record(ev))),
                )
              }
            }
            IdbTxResponse::Record(None)
          }
          _ => IdbTxResponse::Record(None)
        }
      } else if store == checkpoints_store_name {
        match key {
          IdbTxKey::Str(k) =>
            match db.checkpoints.get(k) {
              Some(rec) =>
                IdbTxResponse::Record(Some(IdbRecord::Checkpoint(rec)))
              None => IdbTxResponse::Record(None)
            }
          _ => IdbTxResponse::Record(None)
        }
      } else if store == snapshots_store_name {
        match key {
          IdbTxKey::Str(k) =>
            match db.snapshots.get(k) {
              Some(rec) =>
                IdbTxResponse::Record(
                  Some(IdbRecord::Snapshot(clone_snapshot_record(rec))),
                )
              None => IdbTxResponse::Record(None)
            }
          _ => IdbTxResponse::Record(None)
        }
      } else {
        match (db.projections.get(store), key) {
          (Some(table), IdbTxKey::Str(k)) =>
            match table.get(k) {
              Some(v) =>
                IdbTxResponse::Record(Some(IdbRecord::Projection(v.clone())))
              None => IdbTxResponse::Record(None)
            }
          _ => IdbTxResponse::Record(None)
        }
      }
    }
    IdbTxRequest::GetByIndex(store~, index~, key~) => {
      check_store_in_scope(scope, store)
      guard store == events_store_name else {
        raise @eventing.EventStoreError::StorageError(
          reason="index '\{index}' is only supported on '\{events_store_name}'",
        )
      }
      if index == by_event_id_index {
        match key {
          IdbTxKey::Str(target_id) => {
            for ev in db.events {
              if ev.event_id == target_id {
                return IdbTxResponse::Record(
                  Some(IdbRecord::Event(clone_event_record(ev))),
                )
              }
            }
            IdbTxResponse::Record(None)
          }
          _ => IdbTxResponse::Record(None)
        }
      } else if index == by_stream_version_index {
        match key {
          IdbTxKey::StrBin(sid, svk) => {
            for ev in db.events {
              if ev.stream_id == sid && ev.stream_version_key == svk {
                return IdbTxResponse::Record(
                  Some(IdbRecord::Event(clone_event_record(ev))),
                )
              }
            }
            IdbTxResponse::Record(None)
          }
          _ => IdbTxResponse::Record(None)
        }
      } else {
        raise @eventing.EventStoreError::StorageError(
          reason="unsupported index '\{index}' for GetByIndex",
        )
      }
    }
    IdbTxRequest::ReadCursor(store~, index~, range~, direction~, limit~) => {
      check_store_in_scope(scope, store)
      guard store == events_store_name else {
        raise @eventing.EventStoreError::StorageError(
          reason="ReadCursor is only supported on '\{events_store_name}'",
        )
      }
      let pairs : Array[(IdbTxKey, IdbEventRecord)] = []
      match index {
        None =>
          for ev in db.events {
            let k = IdbTxKey::Bin(ev.global_pos_key)
            if range.contains(k) {
              pairs.push((k, ev))
            }
          }
        Some(idx) if idx == by_stream_version_index =>
          for ev in db.events {
            let k = IdbTxKey::StrBin(ev.stream_id, ev.stream_version_key)
            if range.contains(k) {
              pairs.push((k, ev))
            }
          }
        Some(idx) if idx == by_stream_type_pos_index =>
          for ev in db.events {
            match ev.stream_type {
              Some(st) => {
                let k = IdbTxKey::StrBin(st, ev.global_pos_key)
                if range.contains(k) {
                  pairs.push((k, ev))
                }
              }
              None => ()
            }
          }
        Some(idx) if idx == by_event_id_index =>
          for ev in db.events {
            let k = IdbTxKey::Str(ev.event_id)
            if range.contains(k) {
              pairs.push((k, ev))
            }
          }
        Some(other) =>
          raise @eventing.EventStoreError::StorageError(
            reason="unknown index '\{other}' on '\{events_store_name}'",
          )
      }
      pairs.sort_by((a, b) => {
        let primary = Compare::compare(a.0, b.0)
        if primary != 0 {
          primary
        } else {
          compare_key_bytes(a.1.global_pos_key, b.1.global_pos_key)
        }
      })
      if direction is IdbCursorDirection::Prev {
        pairs.rev_in_place()
      }
      let max_count = match limit {
        Some(n) => if n < 0 { 0 } else { n }
        None => pairs.length()
      }
      let out : Array[IdbRecord] = []
      for i in 0..<pairs.length() {
        if out.length() >= max_count {
          break
        }
        out.push(IdbRecord::Event(clone_event_record(pairs[i].1)))
      }
      IdbTxResponse::Records(ReadOnlyArray::from_array(out))
    }
    IdbTxRequest::Put(store~, key~, value~) => {
      check_store_in_scope(scope, store)
      guard writable else {
        raise @eventing.EventStoreError::StorageError(
          reason="cannot Put in readonly transaction",
        )
      }
      if store == events_store_name {
        guard value is IdbRecord::Event(ev) else {
          raise @eventing.EventStoreError::StorageError(
            reason="invalid record kind for '\{events_store_name}'",
          )
        }
        for existing in db.events {
          if existing.event_id == ev.event_id {
            let sid = @eventing.StreamId(ev.stream_id) catch {
              _ =>
                raise @eventing.EventStoreError::StorageError(
                  reason="duplicate event_id '\{ev.event_id}'",
                )
            }
            let eid = @eventing.EventId(ev.event_id) catch {
              _ =>
                raise @eventing.EventStoreError::StorageError(
                  reason="duplicate event_id '\{ev.event_id}'",
                )
            }
            raise @eventing.EventStoreError::DuplicateEventId(
              stream_id=sid,
              event_id=eid,
            )
          }
          if existing.stream_id == ev.stream_id &&
            existing.stream_version_key == ev.stream_version_key {
            raise @eventing.EventStoreError::StorageError(
              reason="unique index violation on by_stream_version",
            )
          }
          if existing.global_pos_key == ev.global_pos_key {
            raise @eventing.EventStoreError::StorageError(
              reason="duplicate primary key on eventing_events",
            )
          }
        }
        db.events.push(clone_event_record(ev))
        IdbTxResponse::Written
      } else if store == checkpoints_store_name {
        guard (key, value)
          is (Some(IdbTxKey::Str(k)), IdbRecord::Checkpoint(rec)) else {
          raise @eventing.EventStoreError::StorageError(
            reason="invalid key/value for '\{checkpoints_store_name}'",
          )
        }
        db.checkpoints[k] = rec
        IdbTxResponse::Written
      } else if store == snapshots_store_name {
        guard (key, value) is (Some(IdbTxKey::Str(k)), IdbRecord::Snapshot(rec)) else {
          raise @eventing.EventStoreError::StorageError(
            reason="invalid key/value for '\{snapshots_store_name}'",
          )
        }
        db.snapshots[k] = clone_snapshot_record(rec)
        IdbTxResponse::Written
      } else {
        match (db.projections.get(store), key, value) {
          (Some(table), Some(IdbTxKey::Str(k)), IdbRecord::Projection(v)) => {
            table[k] = v.clone()
            IdbTxResponse::Written
          }
          _ =>
            raise @eventing.EventStoreError::StorageError(
              reason="invalid key/value for projection store '\{store}'",
            )
        }
      }
    }
    IdbTxRequest::Delete(store~, key~) => {
      check_store_in_scope(scope, store)
      guard writable else {
        raise @eventing.EventStoreError::StorageError(
          reason="cannot Delete in readonly transaction",
        )
      }
      match (db.projections.get(store), key) {
        (Some(table), IdbTxKey::Str(k)) => {
          table.remove(k)
          IdbTxResponse::Written
        }
        _ =>
          raise @eventing.EventStoreError::StorageError(
            reason="Delete is only supported on declared projection stores",
          )
      }
    }
  }
}

///|
pub impl IdbBackend for InMemoryIdbBackend with fn is_closed(self) {
  self.close_reason_val is Some(_)
}

///|
pub impl IdbBackend for InMemoryIdbBackend with fn close_reason(self) {
  self.close_reason_val
}

///|
pub impl IdbBackend for InMemoryIdbBackend with fn close(self) {
  if self.close_reason_val is None {
    self.close_reason_val = Some(IndexedDbCloseReason::Explicit)
  }
}

///|
pub impl IdbBackend for InMemoryIdbBackend with fn run_tx(
  self,
  stores~,
  mode~,
  start~,
) {
  if self.close_reason_val is Some(_) {
    raise @eventing.EventStoreError::StorageError(
      reason="IndexedDB store is closed",
    )
  }
  let scope : Map[String, Bool] = Map([])
  for s in stores {
    if !self.declared_stores.contains(s) {
      raise @eventing.EventStoreError::StorageError(
        reason="object store '\{s}' does not exist in database",
      )
    }
    scope[s] = true
  }
  let writable = match mode {
    IdbTxMode::ReadOnly => false
    IdbTxMode::ReadWrite(_) => true
  }
  let working = if writable { self.state.clone() } else { self.state }
  let mut step = start()
  for ;; {
    match step {
      IdbTxStep::Complete => {
        if writable {
          self.state = working
        }
        return
      }
      IdbTxStep::Abort(err) => raise err
      IdbTxStep::Batch(requests~, next~) => {
        let resps : Array[IdbTxResponse] = []
        for req in requests {
          resps.push(exec_single_request(working, scope, writable, req))
        }
        step = next(ReadOnlyArray::from_array(resps))
      }
    }
  }
}
