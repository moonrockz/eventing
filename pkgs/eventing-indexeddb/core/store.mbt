///|
/// Result of executing an append transaction before firing post-commit notifications.
priv enum AppendOutcome {
  Committed(@eventing.AppendResult, CommitNotification)
  IdempotentRetry(@eventing.AppendResult)
  EmptyBatch(@eventing.AppendResult)
}

///|
priv struct CommitListenerEntry {
  mut active : Bool
  callback : (CommitNotification) -> Unit
}

///|
priv struct CommitListenerRegistry {
  entries : Array[CommitListenerEntry]
}

///|
fn CommitListenerRegistry::new() -> CommitListenerRegistry {
  { entries: [], }
}

///|
fn CommitListenerRegistry::add(
  self : CommitListenerRegistry,
  listener : (CommitNotification) -> Unit,
) -> () -> Unit {
  let entry : CommitListenerEntry = { active: true, callback: listener, }
  self.entries.push(entry)
  () => {
    entry.active = false
    let kept : Array[CommitListenerEntry] = []
    for item in self.entries {
      if item.active {
        kept.push(item)
      }
    }
    self.entries.clear()
    for item in kept {
      self.entries.push(item)
    }
  }
}

///|
fn CommitListenerRegistry::notify(
  self : CommitListenerRegistry,
  notification : CommitNotification,
) -> Unit {
  let snapshot : Array[CommitListenerEntry] = []
  for entry in self.entries {
    if entry.active {
      snapshot.push(entry)
    }
  }
  for entry in snapshot {
    if entry.active {
      (entry.callback)(notification)
    }
  }
}

///|
/// Pure four-target IndexedDB store engine generic over any `IdbBackend`.
///
/// Coordinates `IndexedDbEventStore[B]`, `IndexedDbCheckpointStore[B]`,
/// `IndexedDbSnapshotStore[B]`, immutable sequential declarative inline projections, and
/// post-commit notification listeners.
pub struct IndexedDbEngine[B] {
  priv backend : B
  priv config : IndexedDbConfig
  priv projections : ReadOnlyArray[&IndexedDbInlineProjection]
  priv commit_listeners : CommitListenerRegistry
}

///|
/// Creates an `IndexedDbEngine[B]` wrapping an already-opened `IdbBackend`.
pub fn[B] IndexedDbEngine::IndexedDbEngine(
  backend~ : B,
  config~ : IndexedDbConfig,
  projections~ : ReadOnlyArray[&IndexedDbInlineProjection] = [],
) -> IndexedDbEngine[B] {
  {
    backend,
    config,
    projections,
    commit_listeners: CommitListenerRegistry::new(),
  }
}

///|
/// Returns the immutable `IndexedDbConfig` for this engine.
pub fn[B] IndexedDbEngine::config(self : IndexedDbEngine[B]) -> IndexedDbConfig {
  self.config
}

///|
/// Returns the underlying `IdbBackend`.
pub fn[B] IndexedDbEngine::backend(self : IndexedDbEngine[B]) -> B {
  self.backend
}

///|
/// Returns whether the underlying backend is closed.
pub fn[B : IdbBackend] IndexedDbEngine::is_closed(
  self : IndexedDbEngine[B],
) -> Bool {
  self.backend.is_closed()
}

///|
/// Returns the reason the store closed, or `None` while open.
pub fn[B : IdbBackend] IndexedDbEngine::close_reason(
  self : IndexedDbEngine[B],
) -> IndexedDbCloseReason? {
  self.backend.close_reason()
}

///|
/// Closes the underlying backend idempotently.
pub fn[B : IdbBackend] IndexedDbEngine::close(
  self : IndexedDbEngine[B],
) -> Unit {
  self.backend.close()
}

///|
/// Returns a new `IndexedDbEngine[B]` with `projection` appended to its immutable inline
/// projection pipeline. Existing engines and derived `EventStore` handles are not mutated.
pub fn[B, P : IndexedDbInlineProjection] IndexedDbEngine::with_inline_projection(
  self : IndexedDbEngine[B],
  projection : P,
) -> IndexedDbEngine[B] {
  let next : Array[&IndexedDbInlineProjection] = []
  for existing in self.projections {
    next.push(existing)
  }
  next.push(projection)
  {
    backend: self.backend,
    config: self.config,
    projections: ReadOnlyArray::from_array(next),
    commit_listeners: self.commit_listeners,
  }
}

///|
/// Registers a post-commit listener invoked synchronously after `tx.oncomplete` of any
/// newly committed non-empty batch (not on empty batches or idempotent retries).
/// Returns an idempotent unsubscribe closure.
pub fn[B] IndexedDbEngine::on_commit(
  self : IndexedDbEngine[B],
  listener : (CommitNotification) -> Unit,
) -> () -> Unit {
  self.commit_listeners.add(listener)
}

///|
/// Returns an `IndexedDbEventStore[B]` handle backed by this engine.
pub fn[B] IndexedDbEngine::event_store(
  self : IndexedDbEngine[B],
) -> IndexedDbEventStore[B] {
  { engine: self, }
}

///|
/// Returns an `IndexedDbCheckpointStore[B]` handle backed by this engine.
pub fn[B] IndexedDbEngine::checkpoint_store(
  self : IndexedDbEngine[B],
) -> IndexedDbCheckpointStore[B] {
  { engine: self, }
}

///|
/// Returns an `IndexedDbSnapshotStore[B]` handle backed by this engine.
pub fn[B] IndexedDbEngine::snapshot_store(
  self : IndexedDbEngine[B],
) -> IndexedDbSnapshotStore[B] {
  { engine: self, }
}

///|
/// Reads a single record from a declared custom projection object store in a `readonly` transaction.
pub async fn[B : IdbBackend] IndexedDbEngine::read_projection(
  self : IndexedDbEngine[B],
  store : ObjectStoreName,
  key : String,
) -> IdbProjectionValue? raise @eventing.EventStoreError {
  self.ensure_open()
  guard self.config.has_projection_store(store) else {
    raise @eventing.EventStoreError::StorageError(
      reason="projection store '\{store}' is not declared in IndexedDbConfig",
    )
  }
  let mut result : IdbProjectionValue? = None
  self.backend.run_tx(stores=[store.as_string()], mode=IdbTxMode::ReadOnly, start=() => {
    IdbTxStep::Batch(
      requests=[
        IdbTxRequest::Get(store=store.as_string(), key=IdbTxKey::Str(key)),
      ],
      next=responses => {
        match responses.get(0) {
          Some(IdbTxResponse::Record(Some(IdbRecord::Projection(v)))) => {
            result = Some(v.clone())
            IdbTxStep::Complete
          }
          Some(IdbTxResponse::Record(None)) => {
            result = None
            IdbTxStep::Complete
          }
          _ =>
            IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected record type in projection store '\{store}'",
              ),
            )
        }
      },
    )
  })
  result
}

///|
fn[B : IdbBackend] IndexedDbEngine::ensure_open(
  self : IndexedDbEngine[B],
) -> Unit raise @eventing.EventStoreError {
  if self.backend.is_closed() {
    raise @eventing.EventStoreError::StorageError(
      reason="IndexedDB store is closed",
    )
  }
}

///|
fn check_batch_unique_event_ids(
  stream_id : @eventing.StreamId,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> Unit raise @eventing.EventStoreError {
  let seen : Map[@eventing.EventId, Bool] = Map([])
  for event in events {
    let id = event.event_id()
    if seen.contains(id) {
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=id)
    }
    seen[id] = true
  }
}

///|
fn resolve_stream_type(
  stream_id : @eventing.StreamId,
  existing_version : @eventing.StreamVersion?,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
) -> @eventing.StreamType? raise @eventing.EventStoreError {
  match existing_version {
    None => supplied_type
    Some(_) =>
      match (existing_type, supplied_type) {
        (existing, None) => existing
        (Some(existing), Some(supplied)) =>
          if existing == supplied {
            Some(existing)
          } else {
            raise @eventing.EventStoreError::InvalidStream(
              stream_id~,
              reason="stream already exists with a different StreamType",
            )
          }
        (None, Some(_)) =>
          raise @eventing.EventStoreError::InvalidStream(
            stream_id~,
            reason="stream already exists without a StreamType",
          )
      }
  }
}

///|
fn decode_event_record(
  record : IdbRecord,
) -> @eventing.StoredEvent[@eventing.Payload] raise @eventing.EventStoreError {
  match record {
    IdbRecord::Event(ev_rec) =>
      ev_rec.to_stored_event() catch {
        err =>
          raise @eventing.EventStoreError::StorageError(
            reason="corrupt IndexedDB event record: \{@debug.to_string(err)}",
          )
      }
    _ =>
      raise @eventing.EventStoreError::StorageError(
        reason="expected event record in '\{events_store_name}'",
      )
  }
}

///|
fn[B] IndexedDbEngine::append_tx_stores(
  self : IndexedDbEngine[B],
) -> ReadOnlyArray[String] {
  let stores : Array[String] = [events_store_name]
  if !self.projections.is_empty() {
    for spec in self.config.projection_stores() {
      stores.push(spec.name().as_string())
    }
  }
  ReadOnlyArray::from_array(stores)
}

///|
fn[B] IndexedDbEngine::run_inline_projections(
  self : IndexedDbEngine[B],
  index : Int32,
  recorded_events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  finish : () -> IdbTxStep,
) -> IdbTxStep {
  if index >= self.projections.length() {
    return finish()
  }
  let projection = self.projections[index]
  let keys = projection.keys_to_read(recorded_events)
  for k in keys {
    if !self.config.has_projection_store(k.store()) {
      return IdbTxStep::Abort(
        @eventing.EventStoreError::StorageError(
          reason="inline projection requested read from undeclared store '\{k.store()}'",
        ),
      )
    }
  }
  let execute_project = (snapshot : IdbProjectionSnapshot) => {
    let ops = projection.project(recorded_events, snapshot) catch {
      err => return IdbTxStep::Abort(err)
    }
    let write_reqs : Array[IdbTxRequest] = []
    for op in ops {
      match op {
        IdbProjectionOp::Put(store~, key~, value~) => {
          if !self.config.has_projection_store(store) {
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="inline projection emitted Put for undeclared store '\{store}'",
              ),
            )
          }
          write_reqs.push(
            IdbTxRequest::Put(
              store=store.as_string(),
              key=Some(IdbTxKey::Str(key)),
              value=IdbRecord::Projection(value.clone()),
            ),
          )
        }
        IdbProjectionOp::Delete(store~, key~) => {
          if !self.config.has_projection_store(store) {
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="inline projection emitted Delete for undeclared store '\{store}'",
              ),
            )
          }
          write_reqs.push(
            IdbTxRequest::Delete(
              store=store.as_string(),
              key=IdbTxKey::Str(key),
            ),
          )
        }
      }
    }
    if write_reqs.is_empty() {
      self.run_inline_projections(index + 1, recorded_events, finish)
    } else {
      IdbTxStep::Batch(requests=ReadOnlyArray::from_array(write_reqs), next=_ => {
        self.run_inline_projections(index + 1, recorded_events, finish)
      })
    }
  }
  if keys.is_empty() {
    execute_project(IdbProjectionSnapshot::from_entries([]))
  } else {
    let read_reqs : Array[IdbTxRequest] = []
    for k in keys {
      read_reqs.push(
        IdbTxRequest::Get(
          store=k.store().as_string(),
          key=IdbTxKey::Str(k.key()),
        ),
      )
    }
    IdbTxStep::Batch(requests=ReadOnlyArray::from_array(read_reqs), next=responses => {
      let entries : Array[(IdbProjectionKey, IdbProjectionValue?)] = []
      for i in 0..<keys.length() {
        match responses.get(i) {
          Some(IdbTxResponse::Record(Some(IdbRecord::Projection(v)))) =>
            entries.push((keys[i], Some(v)))
          Some(IdbTxResponse::Record(None)) => entries.push((keys[i], None))
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected projection read response for store '\{keys[i].store()}'",
              ),
            )
        }
      }
      execute_project(
        IdbProjectionSnapshot::from_entries(ReadOnlyArray::from_array(entries)),
      )
    })
  }
}

///|
/// EventStore implementation backed by an `IndexedDbEngine[B]`.
pub struct IndexedDbEventStore[B] {
  priv engine : IndexedDbEngine[B]
}

///|
async fn[B : IdbBackend] IndexedDbEventStore::append_impl(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  check_batch_unique_event_ids(stream_id, events)
  let sid = stream_id.as_string()
  let mut outcome : AppendOutcome? = None
  let tx_stores = engine.append_tx_stores()
  engine.backend.run_tx(
    stores=tx_stores,
    mode=IdbTxMode::ReadWrite(engine.config.durability()),
    start=() => {
      let head_req = IdbTxRequest::ReadCursor(
        store=events_store_name,
        index=Some(by_stream_version_index),
        range=IdbKeyRange::Bound(
          lower=IdbTxKey::StrBin(sid, min_int64_key()),
          upper=IdbTxKey::StrBin(sid, max_int64_key()),
          lower_open=false,
          upper_open=false,
        ),
        direction=IdbCursorDirection::Prev,
        limit=Some(1),
      )
      let tail_req = IdbTxRequest::ReadCursor(
        store=events_store_name,
        index=None,
        range=IdbKeyRange::All,
        direction=IdbCursorDirection::Prev,
        limit=Some(1),
      )
      IdbTxStep::Batch(requests=[head_req, tail_req], next=responses => {
        let head_records = match responses.get(0) {
          Some(IdbTxResponse::Records(rs)) => rs
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected stream head cursor response",
              ),
            )
        }
        let tail_records = match responses.get(1) {
          Some(IdbTxResponse::Records(rs)) => rs
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected global tail cursor response",
              ),
            )
        }
        let (actual_version, last_stream_position, existing_type) : (
          @eventing.StreamVersion?,
          @eventing.GlobalPosition?,
          @eventing.StreamType?,
        ) = match head_records.get(0) {
          None => (None, None, None)
          Some(rec) => {
            let ev = decode_event_record(rec) catch {
              err => return IdbTxStep::Abort(err)
            }
            (
              Some(ev.stream_version()),
              Some(ev.global_position()),
              ev.stream_type(),
            )
          }
        }
        let max_global_position : @eventing.GlobalPosition? = match
          tail_records.get(0) {
          None => None
          Some(rec) => {
            let ev = decode_event_record(rec) catch {
              err => return IdbTxStep::Abort(err)
            }
            Some(ev.global_position())
          }
        }
        if !expected_version.matches(actual_version) {
          let start_ver_64 : Int64? = match expected_version {
            NoStream => Some(1L)
            Exact(v) =>
              if v.to_int64() < 9_223_372_036_854_775_807L {
                Some(v.to_int64() + 1L)
              } else {
                None
              }
            Any | StreamExists => None
          }
          match (start_ver_64, actual_version) {
            (Some(start_64), Some(actual_v)) if !events.is_empty() &&
              start_64 >= 1L &&
              events.length().to_int64() <= actual_v.to_int64() - start_64 + 1L => {
              let end_64 = start_64 + events.length().to_int64() - 1L
              let start_key = encode_int64_key(start_64) catch {
                _ =>
                  return IdbTxStep::Abort(
                    @eventing.EventStoreError::ConcurrencyConflict(
                      stream_id~,
                      expected=expected_version,
                      actual=actual_version,
                    ),
                  )
              }
              let end_key = encode_int64_key(end_64) catch {
                _ =>
                  return IdbTxStep::Abort(
                    @eventing.EventStoreError::ConcurrencyConflict(
                      stream_id~,
                      expected=expected_version,
                      actual=actual_version,
                    ),
                  )
              }
              let retry_req = IdbTxRequest::ReadCursor(
                store=events_store_name,
                index=Some(by_stream_version_index),
                range=IdbKeyRange::Bound(
                  lower=IdbTxKey::StrBin(sid, start_key),
                  upper=IdbTxKey::StrBin(sid, end_key),
                  lower_open=false,
                  upper_open=false,
                ),
                direction=IdbCursorDirection::Next,
                limit=Some(events.length()),
              )
              return IdbTxStep::Batch(requests=[retry_req], next=retry_resps => {
                let fetched_recs = match retry_resps.get(0) {
                  Some(IdbTxResponse::Records(rs)) => rs
                  _ =>
                    return IdbTxStep::Abort(
                      @eventing.EventStoreError::StorageError(
                        reason="unexpected retry cursor response",
                      ),
                    )
                }
                if fetched_recs.length() != events.length() {
                  return IdbTxStep::Abort(
                    @eventing.EventStoreError::ConcurrencyConflict(
                      stream_id~,
                      expected=expected_version,
                      actual=actual_version,
                    ),
                  )
                }
                let stored : Array[@eventing.StoredEvent[@eventing.Payload]] = []
                for i in 0..<events.length() {
                  let ev = decode_event_record(fetched_recs[i]) catch {
                    err => return IdbTxStep::Abort(err)
                  }
                  if ev.event_id() != events[i].event_id() {
                    return IdbTxStep::Abort(
                      @eventing.EventStoreError::ConcurrencyConflict(
                        stream_id~,
                        expected=expected_version,
                        actual=actual_version,
                      ),
                    )
                  }
                  stored.push(ev)
                }
                let _ = resolve_stream_type(
                  stream_id, actual_version, existing_type, stream_type,
                ) catch {
                  err => return IdbTxStep::Abort(err)
                }
                let last = stored[stored.length() - 1]
                outcome = Some(
                  AppendOutcome::IdempotentRetry(
                    @eventing.AppendResult(
                      stream_id~,
                      next_expected_version=Some(last.stream_version()),
                      last_global_position=Some(last.global_position()),
                      recorded_events=ReadOnlyArray::from_array(stored),
                    ),
                  ),
                )
                IdbTxStep::Complete
              })
            }
            _ =>
              return IdbTxStep::Abort(
                @eventing.EventStoreError::ConcurrencyConflict(
                  stream_id~,
                  expected=expected_version,
                  actual=actual_version,
                ),
              )
          }
        }
        let effective_stream_type = resolve_stream_type(
          stream_id, actual_version, existing_type, stream_type,
        ) catch {
          err => return IdbTxStep::Abort(err)
        }
        if events.is_empty() {
          outcome = Some(
            AppendOutcome::EmptyBatch(
              @eventing.AppendResult(
                stream_id~,
                next_expected_version=actual_version,
                last_global_position=last_stream_position,
                recorded_events=[],
              ),
            ),
          )
          return IdbTxStep::Complete
        }
        let dup_reqs : Array[IdbTxRequest] = []
        for event in events {
          dup_reqs.push(
            IdbTxRequest::GetByIndex(
              store=events_store_name,
              index=by_event_id_index,
              key=IdbTxKey::Str(event.event_id().as_string()),
            ),
          )
        }
        IdbTxStep::Batch(requests=ReadOnlyArray::from_array(dup_reqs), next=dup_resps => {
          for i in 0..<events.length() {
            match dup_resps.get(i) {
              Some(IdbTxResponse::Record(Some(_))) =>
                return IdbTxStep::Abort(
                  @eventing.EventStoreError::DuplicateEventId(
                    stream_id~,
                    event_id=events[i].event_id(),
                  ),
                )
              Some(IdbTxResponse::Record(None)) => ()
              _ =>
                return IdbTxStep::Abort(
                  @eventing.EventStoreError::StorageError(
                    reason="unexpected event_id lookup response",
                  ),
                )
            }
          }
          let recorded_at = engine.config.clock().now()
          let planned : Array[@eventing.StoredEvent[@eventing.Payload]] = []
          let put_reqs : Array[IdbTxRequest] = []
          let mut next_ver = actual_version
          let mut next_pos = max_global_position
          for event in events {
            let ver = match next_ver {
              None => @eventing.StreamVersion::first()
              Some(v) =>
                v.next() catch {
                  _ =>
                    return IdbTxStep::Abort(
                      @eventing.EventStoreError::StorageError(
                        reason="stream version overflow",
                      ),
                    )
                }
            }
            let pos = match next_pos {
              None => @eventing.GlobalPosition::first()
              Some(p) =>
                p.next() catch {
                  _ =>
                    return IdbTxStep::Abort(
                      @eventing.EventStoreError::StorageError(
                        reason="global position overflow",
                      ),
                    )
                }
            }
            let stored = @eventing.StoredEvent(
              event_id=event.event_id(),
              stream_id~,
              stream_type?=effective_stream_type,
              stream_version=ver,
              global_position=pos,
              event_type=event.event_type(),
              schema_version=event.schema_version(),
              recorded_at~,
              metadata=event.metadata(),
              data=event.payload(),
            )
            planned.push(stored)
            put_reqs.push(
              IdbTxRequest::Put(
                store=events_store_name,
                key=None,
                value=IdbRecord::Event(
                  IdbEventRecord::from_stored_event(stored),
                ),
              ),
            )
            next_ver = Some(ver)
            next_pos = Some(pos)
          }
          let recorded_events = ReadOnlyArray::from_array(planned)
          let first_ev = planned[0]
          let last_ev = planned[planned.length() - 1]
          let append_result = @eventing.AppendResult(
            stream_id~,
            next_expected_version=Some(last_ev.stream_version()),
            last_global_position=Some(last_ev.global_position()),
            recorded_events~,
          )
          let notification = CommitNotification(
            database=engine.config.database(),
            stream_id~,
            stream_type=effective_stream_type,
            first_position=first_ev.global_position(),
            last_position=last_ev.global_position(),
            stream_version=last_ev.stream_version(),
          ) catch {
            err =>
              return IdbTxStep::Abort(
                @eventing.EventStoreError::StorageError(
                  reason="invalid commit notification range: \{@debug.to_string(err)}",
                ),
              )
          }
          IdbTxStep::Batch(requests=ReadOnlyArray::from_array(put_reqs), next=_ => {
            engine.run_inline_projections(0, recorded_events, () => {
              outcome = Some(
                AppendOutcome::Committed(append_result, notification),
              )
              IdbTxStep::Complete
            })
          })
        })
      })
    },
  )
  match outcome {
    Some(AppendOutcome::Committed(res, notification)) => {
      engine.commit_listeners.notify(notification)
      res
    }
    Some(AppendOutcome::IdempotentRetry(res)) => res
    Some(AppendOutcome::EmptyBatch(res)) => res
    None =>
      raise @eventing.EventStoreError::StorageError(
        reason="append transaction completed without result",
      )
  }
}

///|
async fn[B : IdbBackend] IndexedDbEventStore::read_stream_impl(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  let sid = stream_id.as_string()
  let limit = options.batch_size().map(bs => bs.to_int())
  let (range, direction) : (IdbKeyRange, IdbCursorDirection) = match
    options.direction() {
    Forward => {
      let lower_key = match options.from_version() {
        None => min_int64_key()
        Some(v) => stream_version_key(v)
      }
      (
        IdbKeyRange::Bound(
          lower=IdbTxKey::StrBin(sid, lower_key),
          upper=IdbTxKey::StrBin(sid, max_int64_key()),
          lower_open=false,
          upper_open=false,
        ),
        IdbCursorDirection::Next,
      )
    }
    Backward => {
      let upper_key = match options.from_version() {
        None => max_int64_key()
        Some(v) => stream_version_key(v)
      }
      (
        IdbKeyRange::Bound(
          lower=IdbTxKey::StrBin(sid, min_int64_key()),
          upper=IdbTxKey::StrBin(sid, upper_key),
          lower_open=false,
          upper_open=false,
        ),
        IdbCursorDirection::Prev,
      )
    }
  }
  let mut result : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] = []
  engine.backend.run_tx(stores=[events_store_name], mode=IdbTxMode::ReadOnly, start=() => {
    IdbTxStep::Batch(
      requests=[
        IdbTxRequest::ReadCursor(
          store=events_store_name,
          index=Some(by_stream_version_index),
          range~,
          direction~,
          limit~,
        ),
      ],
      next=responses => {
        let recs = match responses.get(0) {
          Some(IdbTxResponse::Records(rs)) => rs
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected read_stream cursor response",
              ),
            )
        }
        let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
        for rec in recs {
          let ev = decode_event_record(rec) catch {
            err => return IdbTxStep::Abort(err)
          }
          out.push(ev)
        }
        result = ReadOnlyArray::from_array(out)
        IdbTxStep::Complete
      },
    )
  })
  result
}

///|
async fn[B : IdbBackend] IndexedDbEventStore::read_all_impl(
  self : IndexedDbEventStore[B],
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  if options.after_position() is Some(pos) &&
    pos.to_int64() == 9_223_372_036_854_775_807L {
    return []
  }
  let limit = options.batch_size().map(bs => bs.to_int())
  let (index, range) : (String?, IdbKeyRange) = match options.stream_type() {
    None =>
      match options.after_position() {
        None => (None, IdbKeyRange::All)
        Some(pos) =>
          (
            None,
            IdbKeyRange::LowerBound(
              key=IdbTxKey::Bin(global_position_key(pos)),
              open=true,
            ),
          )
      }
    Some(st) => {
      let st_str = st.as_string()
      match options.after_position() {
        None =>
          (
            Some(by_stream_type_pos_index),
            IdbKeyRange::Bound(
              lower=IdbTxKey::StrBin(st_str, min_int64_key()),
              upper=IdbTxKey::StrBin(st_str, max_int64_key()),
              lower_open=false,
              upper_open=false,
            ),
          )
        Some(pos) =>
          (
            Some(by_stream_type_pos_index),
            IdbKeyRange::Bound(
              lower=IdbTxKey::StrBin(st_str, global_position_key(pos)),
              upper=IdbTxKey::StrBin(st_str, max_int64_key()),
              lower_open=true,
              upper_open=false,
            ),
          )
      }
    }
  }
  let mut result : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] = []
  engine.backend.run_tx(stores=[events_store_name], mode=IdbTxMode::ReadOnly, start=() => {
    IdbTxStep::Batch(
      requests=[
        IdbTxRequest::ReadCursor(
          store=events_store_name,
          index~,
          range~,
          direction=IdbCursorDirection::Next,
          limit~,
        ),
      ],
      next=responses => {
        let recs = match responses.get(0) {
          Some(IdbTxResponse::Records(rs)) => rs
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected read_all cursor response",
              ),
            )
        }
        let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
        for rec in recs {
          let ev = decode_event_record(rec) catch {
            err => return IdbTxStep::Abort(err)
          }
          out.push(ev)
        }
        result = ReadOnlyArray::from_array(out)
        IdbTxStep::Complete
      },
    )
  })
  result
}

///|
async fn[B : IdbBackend] IndexedDbEventStore::stream_version_impl(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  let sid = stream_id.as_string()
  let mut result : @eventing.StreamVersion? = None
  engine.backend.run_tx(stores=[events_store_name], mode=IdbTxMode::ReadOnly, start=() => {
    IdbTxStep::Batch(
      requests=[
        IdbTxRequest::ReadCursor(
          store=events_store_name,
          index=Some(by_stream_version_index),
          range=IdbKeyRange::Bound(
            lower=IdbTxKey::StrBin(sid, min_int64_key()),
            upper=IdbTxKey::StrBin(sid, max_int64_key()),
            lower_open=false,
            upper_open=false,
          ),
          direction=IdbCursorDirection::Prev,
          limit=Some(1),
        ),
      ],
      next=responses => {
        let recs = match responses.get(0) {
          Some(IdbTxResponse::Records(rs)) => rs
          _ =>
            return IdbTxStep::Abort(
              @eventing.EventStoreError::StorageError(
                reason="unexpected stream_version cursor response",
              ),
            )
        }
        match recs.get(0) {
          None => {
            result = None
            IdbTxStep::Complete
          }
          Some(rec) => {
            let ev = decode_event_record(rec) catch {
              err => return IdbTxStep::Abort(err)
            }
            result = Some(ev.stream_version())
            IdbTxStep::Complete
          }
        }
      },
    )
  })
  result
}

///|
/// Atomically appends a batch of proposed events to `stream_id` if `expected_version` matches.
pub async fn[B : IdbBackend] IndexedDbEventStore::append(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type~ : @eventing.StreamType? = None,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
/// Reads recorded events in `stream_id` according to `options`.
pub async fn[B : IdbBackend] IndexedDbEventStore::read_stream(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
  options~ : @eventing.ReadStreamOptions = @eventing.ReadStreamOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.read_stream_impl(stream_id, options)
}

///|
/// Reads recorded events from the global log in ascending `GlobalPosition` order.
pub async fn[B : IdbBackend] IndexedDbEventStore::read_all(
  self : IndexedDbEventStore[B],
  options~ : @eventing.ReadAllOptions = @eventing.ReadAllOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.read_all_impl(options)
}

///|
/// Returns the latest `StreamVersion` of `stream_id`, or `None` if absent.
pub async fn[B : IdbBackend] IndexedDbEventStore::stream_version(
  self : IndexedDbEventStore[B],
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  self.stream_version_impl(stream_id)
}

///|
pub impl[B : IdbBackend] @eventing.EventStore for IndexedDbEventStore[B] with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
pub impl[B : IdbBackend] @eventing.EventStore for IndexedDbEventStore[B] with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_stream_impl(stream_id, options)
}

///|
pub impl[B : IdbBackend] @eventing.EventStore for IndexedDbEventStore[B] with fn read_all(
  self,
  options~,
) {
  self.read_all_impl(options)
}

///|
pub impl[B : IdbBackend] @eventing.EventStore for IndexedDbEventStore[B] with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_impl(stream_id)
}

///|
/// CheckpointStore implementation backed by an `IndexedDbEngine[B]`.
pub struct IndexedDbCheckpointStore[B] {
  priv engine : IndexedDbEngine[B]
}

///|
/// Loads the last committed `GlobalPosition` for `projection`, or `None` if absent.
pub async fn[B : IdbBackend] IndexedDbCheckpointStore::load(
  self : IndexedDbCheckpointStore[B],
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  let mut result : @eventing.GlobalPosition? = None
  engine.backend.run_tx(
    stores=[checkpoints_store_name],
    mode=IdbTxMode::ReadOnly,
    start=() => {
      IdbTxStep::Batch(
        requests=[
          IdbTxRequest::Get(
            store=checkpoints_store_name,
            key=IdbTxKey::Str(projection.as_string()),
          ),
        ],
        next=responses => {
          match responses.get(0) {
            Some(IdbTxResponse::Record(None)) => {
              result = None
              IdbTxStep::Complete
            }
            Some(IdbTxResponse::Record(Some(IdbRecord::Checkpoint(rec)))) =>
              try rec.to_global_position() catch {
                err =>
                  IdbTxStep::Abort(
                    @eventing.EventStoreError::StorageError(
                      reason="corrupt IndexedDB checkpoint record: \{@debug.to_string(err)}",
                    ),
                  )
              } noraise {
                pos => {
                  result = Some(pos)
                  IdbTxStep::Complete
                }
              }
            _ =>
              IdbTxStep::Abort(
                @eventing.EventStoreError::StorageError(
                  reason="unexpected checkpoint lookup response",
                ),
              )
          }
        },
      )
    },
  )
  result
}

///|
/// Persists or overwrites the committed `GlobalPosition` for `projection`.
pub async fn[B : IdbBackend] IndexedDbCheckpointStore::save(
  self : IndexedDbCheckpointStore[B],
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  engine.backend.run_tx(
    stores=[checkpoints_store_name],
    mode=IdbTxMode::ReadWrite(engine.config.durability()),
    start=() => {
      IdbTxStep::Batch(
        requests=[
          IdbTxRequest::Put(
            store=checkpoints_store_name,
            key=Some(IdbTxKey::Str(projection.as_string())),
            value=IdbRecord::Checkpoint(
              IdbCheckpointRecord::from_global_position(position),
            ),
          ),
        ],
        next=_ => IdbTxStep::Complete,
      )
    },
  )
}

///|
pub impl[B : IdbBackend] @eventing.CheckpointStore for IndexedDbCheckpointStore[
  B,
] with fn load(self, projection) {
  IndexedDbCheckpointStore::load(self, projection)
}

///|
pub impl[B : IdbBackend] @eventing.CheckpointStore for IndexedDbCheckpointStore[
  B,
] with fn save(self, projection, position) {
  IndexedDbCheckpointStore::save(self, projection, position)
}

///|
/// SnapshotStore implementation backed by an `IndexedDbEngine[B]`.
pub struct IndexedDbSnapshotStore[B] {
  priv engine : IndexedDbEngine[B]
}

///|
/// Loads the latest `Snapshot` for `stream_id`, or `None` if absent.
pub async fn[B : IdbBackend] IndexedDbSnapshotStore::load(
  self : IndexedDbSnapshotStore[B],
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  let mut result : @eventing.Snapshot? = None
  engine.backend.run_tx(
    stores=[snapshots_store_name],
    mode=IdbTxMode::ReadOnly,
    start=() => {
      IdbTxStep::Batch(
        requests=[
          IdbTxRequest::Get(
            store=snapshots_store_name,
            key=IdbTxKey::Str(stream_id.as_string()),
          ),
        ],
        next=responses => {
          match responses.get(0) {
            Some(IdbTxResponse::Record(None)) => {
              result = None
              IdbTxStep::Complete
            }
            Some(IdbTxResponse::Record(Some(IdbRecord::Snapshot(rec)))) =>
              try rec.to_snapshot(stream_id) catch {
                err =>
                  IdbTxStep::Abort(
                    @eventing.EventStoreError::StorageError(
                      reason="corrupt IndexedDB snapshot record: \{@debug.to_string(err)}",
                    ),
                  )
              } noraise {
                snap => {
                  result = Some(snap)
                  IdbTxStep::Complete
                }
              }
            _ =>
              IdbTxStep::Abort(
                @eventing.EventStoreError::StorageError(
                  reason="unexpected snapshot lookup response",
                ),
              )
          }
        },
      )
    },
  )
  result
}

///|
/// Persists or overwrites the latest `Snapshot` for `snapshot.stream_id()`.
pub async fn[B : IdbBackend] IndexedDbSnapshotStore::save(
  self : IndexedDbSnapshotStore[B],
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  let engine = self.engine
  engine.ensure_open()
  engine.backend.run_tx(
    stores=[snapshots_store_name],
    mode=IdbTxMode::ReadWrite(engine.config.durability()),
    start=() => {
      IdbTxStep::Batch(
        requests=[
          IdbTxRequest::Put(
            store=snapshots_store_name,
            key=Some(IdbTxKey::Str(snapshot.stream_id().as_string())),
            value=IdbRecord::Snapshot(
              IdbSnapshotRecord::from_snapshot(snapshot),
            ),
          ),
        ],
        next=_ => IdbTxStep::Complete,
      )
    },
  )
}

///|
pub impl[B : IdbBackend] @eventing.SnapshotStore for IndexedDbSnapshotStore[B] with fn load(
  self,
  stream_id,
) {
  IndexedDbSnapshotStore::load(self, stream_id)
}

///|
pub impl[B : IdbBackend] @eventing.SnapshotStore for IndexedDbSnapshotStore[B] with fn save(
  self,
  snapshot,
) {
  IndexedDbSnapshotStore::save(self, snapshot)
}
