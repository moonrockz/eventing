///|
/// Single-threaded, session-scoped, kind-tagged handle registry owned by `moonbit-eventing-rt`.

///|
priv struct ManagedJsonlStore {
  store : @eventing_jsonl.JsonlStore
  clock_slot : Ref[@eventing.Timestamp]
  is_custom_clock : Bool
}

///|
priv struct ManagedSqliteDatabase {
  db : @eventing_sqlite.SqliteDatabase
  clock_slot : Ref[@eventing.Timestamp]
  is_custom_clock : Bool
  callback_timeout_ms : Int32
}

///|
priv struct ManagedPgStore {
  pool : @eventing_postgres.PgPool
  config_dto : @pg_wire.PgStoreConfigDto
  callback_timeout_ms : Int32
}

///|
priv enum HandleValue {
  JsonlStore(ManagedJsonlStore)
  SqliteDatabase(ManagedSqliteDatabase)
  PgPool(@eventing_postgres.PgPool)
  PgStore(ManagedPgStore)
  PgListener(@eventing_postgres.PgNotificationListener)
  PgLease(@eventing_postgres.PgLeaderLease)
}

///|
fn HandleValue::kind_name(self : HandleValue) -> String {
  match self {
    JsonlStore(_) => "JsonlStore"
    SqliteDatabase(_) => "SqliteDatabase"
    PgPool(_) => "PgPool"
    PgStore(_) => "PgEventStore"
    PgListener(_) => "PgNotificationListener"
    PgLease(_) => "PgLeaderLease"
  }
}

///|
priv struct HandleRecord {
  session_id : UInt64
  mut closed : Bool
  value : HandleValue
}

///|
priv struct HandleRegistry {
  mut next_id : UInt64
  entries : Map[UInt64, HandleRecord]
}

///|
fn HandleRegistry::new() -> HandleRegistry {
  { next_id: 1UL, entries: Map([]), }
}

///|
fn HandleRegistry::insert(
  self : HandleRegistry,
  session_id : UInt64,
  value : HandleValue,
) -> UInt64 {
  let id = self.next_id
  self.next_id = id + 1UL
  self.entries[id] = { session_id, closed: false, value, }
  id
}

///|
priv suberror HandleLookupError {
  NotFound(String)
  WrongKind(String)
  AlreadyClosed(String)
}

///|
fn handle_lookup_error_to_bridge(
  err : HandleLookupError,
) -> (@pg_wire.BridgeErrorCode, String) {
  match err {
    NotFound(reason) => (@pg_wire.BridgeErrorCode::InvalidHandle, reason)
    WrongKind(reason) => (@pg_wire.BridgeErrorCode::WrongHandleKind, reason)
    AlreadyClosed(reason) => (@pg_wire.BridgeErrorCode::HandleClosed, reason)
  }
}

///|
fn HandleRegistry::lookup(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> HandleRecord raise HandleLookupError {
  match self.entries.get(handle_id) {
    None => raise NotFound("handle \{handle_id} does not exist")
    Some(rec) => {
      if rec.session_id != session_id {
        raise NotFound(
          "handle \{handle_id} is not owned by session \{session_id}",
        )
      }
      if rec.closed {
        raise AlreadyClosed("handle \{handle_id} has been closed")
      }
      rec
    }
  }
}

///|
fn HandleRegistry::get_jsonl(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> ManagedJsonlStore raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    JsonlStore(m) => m
    other =>
      raise WrongKind(
        "expected JsonlStore for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
fn HandleRegistry::get_sqlite(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> ManagedSqliteDatabase raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    SqliteDatabase(m) => m
    other =>
      raise WrongKind(
        "expected SqliteDatabase for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
fn HandleRegistry::get_pg_pool(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> @eventing_postgres.PgPool raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    PgPool(p) => p
    other =>
      raise WrongKind(
        "expected PgPool for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
fn HandleRegistry::get_pg_store(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> ManagedPgStore raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    PgStore(s) => s
    other =>
      raise WrongKind(
        "expected PgEventStore for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
fn HandleRegistry::get_pg_listener(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> @eventing_postgres.PgNotificationListener raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    PgListener(l) => l
    other =>
      raise WrongKind(
        "expected PgNotificationListener for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
fn HandleRegistry::get_pg_lease(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> @eventing_postgres.PgLeaderLease raise HandleLookupError {
  let rec = self.lookup(session_id, handle_id)
  match rec.value {
    PgLease(l) => l
    other =>
      raise WrongKind(
        "expected PgLeaderLease for handle \{handle_id}, found \{other.kind_name()}",
      )
  }
}

///|
async fn close_handle_value(value : HandleValue) -> Unit noraise {
  match value {
    JsonlStore(m) => m.store.close()
    SqliteDatabase(m) => m.db.close()
    PgPool(p) => p.close()
    // PgStore is a lightweight view borrowing a PgPool owned by its own handle.
    PgStore(_) => ()
    PgListener(l) => l.close()
    PgLease(l) => l.close()
  }
}

///|
/// Close a single handle owned by `session_id` (marking it closed so later use yields `handleClosed`).
async fn HandleRegistry::close_handle(
  self : HandleRegistry,
  session_id : UInt64,
  handle_id : UInt64,
) -> Unit raise HandleLookupError {
  match self.entries.get(handle_id) {
    None => raise NotFound("handle \{handle_id} does not exist")
    Some(rec) => {
      if rec.session_id != session_id {
        raise NotFound(
          "handle \{handle_id} is not owned by session \{session_id}",
        )
      }
      if !rec.closed {
        rec.closed = true
        close_handle_value(rec.value)
      }
    }
  }
}

///|
/// Close and remove all handles owned by `session_id` when that session closes.
async fn HandleRegistry::close_session_handles(
  self : HandleRegistry,
  session_id : UInt64,
) -> Unit noraise {
  let owned_ids : Array[UInt64] = []
  for id, rec in self.entries {
    if rec.session_id == session_id {
      owned_ids.push(id)
    }
  }
  for id in owned_ids {
    if self.entries.get(id) is Some(rec) {
      self.entries.remove(id)
      if !rec.closed {
        rec.closed = true
        close_handle_value(rec.value)
      }
    }
  }
}

///|
/// Build a `@eventing.Clock` from `"system"`, `"fixed"`, or `"custom"` clock mode strings.
fn build_native_clock(
  mode : String,
  initial_millis_str : String,
) -> (@eventing.Clock, Ref[@eventing.Timestamp], Bool) raise @wire.WireDecodeError {
  match mode {
    "system" => {
      let slot = Ref(@eventing.Timestamp::zero())
      let clock = @eventing.Clock(fn() { system_now_timestamp() })
      (clock, slot, false)
    }
    "fixed" => {
      let millis = @wire.parse_int64_decimal(
        initial_millis_str,
        field="initialMillis",
      )
      let ts = @eventing.Timestamp(millis) catch {
        err =>
          raise @wire.WireDecodeError::InvalidDomainValue(
            field="initialMillis",
            reason=@debug.to_string(err),
          )
      }
      let slot = Ref(ts)
      let clock = @eventing.Clock(fn() { slot.val })
      (clock, slot, false)
    }
    "custom" => {
      let millis = @wire.parse_int64_decimal(
        initial_millis_str,
        field="initialMillis",
      )
      let ts = @eventing.Timestamp(millis) catch {
        err =>
          raise @wire.WireDecodeError::InvalidDomainValue(
            field="initialMillis",
            reason=@debug.to_string(err),
          )
      }
      let slot = Ref(ts)
      let clock = @eventing.Clock(fn() { slot.val })
      (clock, slot, true)
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="ClockMode", tag=mode)
  }
}

///|
/// If the request object contains `"timestamp"`, parse it and stamp `clock_slot` when custom clock is active.
fn maybe_stamp_clock(
  map : Map[String, Json],
  clock_slot : Ref[@eventing.Timestamp],
  is_custom_clock : Bool,
) -> Unit raise @wire.WireDecodeError {
  if map.get("timestamp") is Some(v) {
    let ts = @wire.decode_timestamp(v)
    if is_custom_clock {
      clock_slot.val = ts
    }
  }
}
