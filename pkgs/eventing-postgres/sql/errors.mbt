///|
/// Parse failure raised when constructing a `SqlState` from invalid text.
#derive(Eq, Debug)
pub suberror SqlStateError {
  /// The supplied SQLSTATE text is not exactly 5 ASCII characters long.
  InvalidLength(input~ : String, actual_length~ : Int32)
  /// The supplied SQLSTATE text contains a character outside uppercase ASCII `[0-9A-Z]`.
  InvalidCharacter(input~ : String, ch~ : Char)
}

///|
/// A validated 5-character PostgreSQL SQLSTATE code (`[0-9A-Z]{5}`, for example `"23505"`).
#derive(Eq, Compare, Hash, Debug)
pub struct SqlState {
  priv code : String
}

///|
fn is_sqlstate_char(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 48 && code <= 57) || (code >= 65 && code <= 90)
}

///|
/// Parse raw text into a validated 5-character PostgreSQL `SqlState`.
///
/// Rejects strings whose length is not 5 or that contain any character outside `[0-9A-Z]`.
pub fn SqlState::SqlState(code : String) -> SqlState raise SqlStateError {
  for c in code {
    if !is_sqlstate_char(c) {
      raise SqlStateError::InvalidCharacter(input=code, ch=c)
    }
  }
  let len = code.length()
  if len != 5 {
    raise SqlStateError::InvalidLength(input=code, actual_length=len)
  }
  SqlState::{ code, }
}

///|
/// Parse an optional raw SQLSTATE string from a driver error, returning `None` when absent or
/// syntactically invalid.
pub fn SqlState::parse_optional(raw : String?) -> SqlState? {
  match raw {
    None => None
    Some(text) => Some(SqlState::SqlState(text)) catch { _ => None }
  }
}

///|
/// PostgreSQL `unique_violation` (`23505`).
pub fn SqlState::unique_violation() -> SqlState {
  SqlState::{ code: "23505", }
}

///|
/// PostgreSQL `in_failed_sql_transaction` (`25P02`).
pub fn SqlState::in_failed_sql_transaction() -> SqlState {
  SqlState::{ code: "25P02", }
}

///|
/// PostgreSQL `serialization_failure` (`40001`).
pub fn SqlState::serialization_failure() -> SqlState {
  SqlState::{ code: "40001", }
}

///|
/// PostgreSQL `deadlock_detected` (`40P01`).
pub fn SqlState::deadlock_detected() -> SqlState {
  SqlState::{ code: "40P01", }
}

///|
/// Return the 5-character SQLSTATE code string.
pub fn SqlState::as_string(self : SqlState) -> String {
  self.code
}

///|
pub impl Show for SqlState with fn output(self, logger) {
  logger.write_string(self.code)
}

///|
/// Coarse server error category mirrored from `moondb::ErrorKind` without coupling the pure
/// four-target `sql` package to driver packages.
#derive(Eq, Debug)
pub(all) enum PgErrorKind {
  Interface
  Database
  Data
  Operational
  Integrity
  Programming
  Internal
  NotSupported
}

///|
/// Structured PostgreSQL server error metadata extracted from `DbError::Server`.
///
/// Intentionally omits free-form `message` text so error classification cannot depend on
/// fragile message-string matching.
#derive(Eq, Debug)
pub struct PgServerErrorInfo {
  priv kind : PgErrorKind
  priv sqlstate : SqlState?
  priv vendor_code : Int32?
}

///|
/// Construct a `PgServerErrorInfo` from structured driver error fields.
pub fn PgServerErrorInfo::PgServerErrorInfo(
  kind~ : PgErrorKind,
  sqlstate~ : SqlState? = None,
  vendor_code~ : Int32? = None,
) -> PgServerErrorInfo {
  PgServerErrorInfo::{ kind, sqlstate, vendor_code, }
}

///|
/// Construct a `PgServerErrorInfo` from raw optional SQLSTATE text returned by a driver.
pub fn PgServerErrorInfo::from_raw(
  kind~ : PgErrorKind,
  sqlstate~ : String? = None,
  vendor_code~ : Int32? = None,
) -> PgServerErrorInfo {
  PgServerErrorInfo::{
    kind,
    sqlstate: SqlState::parse_optional(sqlstate),
    vendor_code,
  }
}

///|
/// Return the coarse `PgErrorKind`.
pub fn PgServerErrorInfo::kind(self : PgServerErrorInfo) -> PgErrorKind {
  self.kind
}

///|
/// Return the parsed optional `SqlState`.
pub fn PgServerErrorInfo::sqlstate(self : PgServerErrorInfo) -> SqlState? {
  self.sqlstate
}

///|
/// Return the optional numeric vendor error code (`None` for PostgreSQL `moonpostgres` errors).
pub fn PgServerErrorInfo::vendor_code(self : PgServerErrorInfo) -> Int32? {
  self.vendor_code
}

///|
/// Structured classification of a PostgreSQL server error derived exclusively from
/// `PgErrorKind`, `SqlState`, and `vendor_code`.
#derive(Eq, Debug)
pub(all) enum PgErrorClass {
  /// PostgreSQL `UNIQUE` constraint violation (`kind == Integrity`,
  /// `sqlstate == Some("23505")`, `vendor_code == None`).
  UniqueViolation
  /// PostgreSQL aborted transaction state (`sqlstate == Some("25P02")`).
  AbortedTransaction
  /// Retryable PostgreSQL concurrency failure (`sqlstate == Some("40001")` or `Some("40P01")`).
  TransientConcurrency
  /// Any other server error, preserving structured `kind` and optional `sqlstate`.
  Other(kind~ : PgErrorKind, sqlstate~ : SqlState?)
}

///|
/// Classify structured PostgreSQL server error metadata without inspecting message text.
///
/// Recognizes `UniqueViolation` strictly when `kind == Integrity`, `sqlstate == Some("23505")`,
/// and `vendor_code == None` (the exact `moonpostgres@0.7.3` shape).
pub fn classify_server_error(info : PgServerErrorInfo) -> PgErrorClass {
  if info.kind == PgErrorKind::Integrity &&
    info.sqlstate == Some(SqlState::unique_violation()) &&
    info.vendor_code is None {
    return PgErrorClass::UniqueViolation
  }
  match info.sqlstate {
    Some(state) =>
      if state == SqlState::in_failed_sql_transaction() {
        PgErrorClass::AbortedTransaction
      } else if state == SqlState::serialization_failure() ||
        state == SqlState::deadlock_detected() {
        PgErrorClass::TransientConcurrency
      } else {
        PgErrorClass::Other(kind=info.kind, sqlstate=info.sqlstate)
      }
    None => PgErrorClass::Other(kind=info.kind, sqlstate=None)
  }
}

///|
/// Scan a batch of `EventId` values before touching PostgreSQL and return the first duplicated
/// `EventId` in encounter order, or `None` when all IDs in the batch are distinct.
pub fn find_duplicate_event_id(
  event_ids : ReadOnlyArray[@eventing.EventId],
) -> @eventing.EventId? {
  let seen : Map[@eventing.EventId, Bool] = Map([], capacity=event_ids.length())
  for event_id in event_ids {
    if seen.contains(event_id) {
      return Some(event_id)
    }
    seen[event_id] = true
  }
  None
}

///|
/// Observed committed stream state inspected after recovering from a `SQLSTATE 23505` violation.
#derive(Eq, Debug)
pub struct StreamConflictSnapshot {
  priv actual_version : @eventing.StreamVersion?
  priv committed_prefix_event_ids : ReadOnlyArray[@eventing.EventId]
  priv colliding_event_id : @eventing.EventId?
}

///|
/// Construct an immutable `StreamConflictSnapshot` describing post-conflict stream state.
pub fn StreamConflictSnapshot::StreamConflictSnapshot(
  actual_version~ : @eventing.StreamVersion? = None,
  committed_prefix_event_ids~ : ReadOnlyArray[@eventing.EventId] = [],
  colliding_event_id~ : @eventing.EventId? = None,
) -> StreamConflictSnapshot {
  StreamConflictSnapshot::{
    actual_version,
    committed_prefix_event_ids,
    colliding_event_id,
  }
}

///|
/// Return the observed committed stream version (`None` if the stream does not exist).
pub fn StreamConflictSnapshot::actual_version(
  self : StreamConflictSnapshot,
) -> @eventing.StreamVersion? {
  self.actual_version
}

///|
/// Return the committed `EventId` sequence starting at the expected append position.
pub fn StreamConflictSnapshot::committed_prefix_event_ids(
  self : StreamConflictSnapshot,
) -> ReadOnlyArray[@eventing.EventId] {
  self.committed_prefix_event_ids
}

///|
/// Return the first incoming `EventId` already present in the events table (on any stream), if any.
pub fn StreamConflictSnapshot::colliding_event_id(
  self : StreamConflictSnapshot,
) -> @eventing.EventId? {
  self.colliding_event_id
}

///|
/// Pure resolution outcome for a recovered `SQLSTATE 23505` unique violation.
#derive(Eq, Debug)
pub(all) enum UniqueViolationResolution {
  /// Retry the append against the newly committed stream row (for example `ExpectedVersion::Any`
  /// first-append creation race).
  RetryAppend
  /// Incoming `EventId`s match the committed prefix at the pre-append `ExpectedVersion`; return
  /// the original committed `AppendResult` without rewriting rows or re-running inline projections.
  IdempotentRetry
  /// Fail the append with a typed `@eventing.EventStoreError` (`DuplicateEventId` or
  /// `ConcurrencyConflict`).
  Fail(@eventing.EventStoreError)
}

///|
/// Deterministically normalize a recovered `SQLSTATE 23505` unique violation using `expected`,
/// the incoming `EventId` batch, and the post-conflict `StreamConflictSnapshot`.
pub fn resolve_unique_violation(
  stream_id~ : @eventing.StreamId,
  expected~ : @eventing.ExpectedVersion,
  incoming_event_ids~ : ReadOnlyArray[@eventing.EventId],
  snapshot~ : StreamConflictSnapshot,
) -> UniqueViolationResolution {
  match expected {
    Any =>
      match snapshot.colliding_event_id {
        Some(event_id) =>
          UniqueViolationResolution::Fail(
            @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~),
          )
        None => UniqueViolationResolution::RetryAppend
      }
    NoStream | Exact(_) =>
      if !incoming_event_ids.is_empty() &&
        snapshot.committed_prefix_event_ids == incoming_event_ids {
        UniqueViolationResolution::IdempotentRetry
      } else if expected.matches(snapshot.actual_version) {
        match snapshot.colliding_event_id {
          Some(event_id) =>
            UniqueViolationResolution::Fail(
              @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~),
            )
          None =>
            UniqueViolationResolution::Fail(
              @eventing.EventStoreError::ConcurrencyConflict(
                stream_id~,
                expected~,
                actual=snapshot.actual_version,
              ),
            )
        }
      } else {
        UniqueViolationResolution::Fail(
          @eventing.EventStoreError::ConcurrencyConflict(
            stream_id~,
            expected~,
            actual=snapshot.actual_version,
          ),
        )
      }
    StreamExists =>
      match snapshot.colliding_event_id {
        Some(event_id) =>
          UniqueViolationResolution::Fail(
            @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~),
          )
        None =>
          match snapshot.actual_version {
            Some(_) => UniqueViolationResolution::RetryAppend
            None =>
              UniqueViolationResolution::Fail(
                @eventing.EventStoreError::ConcurrencyConflict(
                  stream_id~,
                  expected~,
                  actual=None,
                ),
              )
          }
      }
  }
}

///|
/// Transaction ownership context controlling `SQLSTATE 23505` recovery before post-conflict
/// inspection or retry so PostgreSQL never enters `SQLSTATE 25P02` (`in_failed_sql_transaction`).
#derive(Eq, Debug)
pub(all) enum PgTxContext {
  /// Autocommit mode (no enclosing transaction; single roundtrip on the normal path).
  Autocommit
  /// Store-owned transaction (for example inline projections): roll back on error and re-open
  /// with `BEGIN` before retrying.
  StoreOwnedTx
  /// Caller-owned outer transaction: guard the append with `SAVEPOINT` and roll back to the
  /// savepoint on error so the outer transaction stays healthy and un-aborted.
  CallerOwnedTxSavepoint
}

///|
/// Return the SQL statements to execute immediately before an append attempt under `self`.
pub fn PgTxContext::before_attempt_sql(
  self : PgTxContext,
) -> ReadOnlyArray[String] {
  match self {
    Autocommit | StoreOwnedTx => []
    CallerOwnedTxSavepoint => ["SAVEPOINT eventing_append_sp"]
  }
}

///|
/// Return the SQL statements to execute immediately after a successful append attempt under `self`.
pub fn PgTxContext::on_success_sql(self : PgTxContext) -> ReadOnlyArray[String] {
  match self {
    Autocommit | StoreOwnedTx => []
    CallerOwnedTxSavepoint => ["RELEASE SAVEPOINT eventing_append_sp"]
  }
}

///|
/// Return the SQL statements to recover transaction state after an error under `self` before
/// running post-conflict inspection or retry, avoiding `SQLSTATE 25P02`.
pub fn PgTxContext::on_error_recovery_sql(
  self : PgTxContext,
) -> ReadOnlyArray[String] {
  match self {
    Autocommit => []
    StoreOwnedTx => ["ROLLBACK"]
    CallerOwnedTxSavepoint =>
      [
        "ROLLBACK TO SAVEPOINT eventing_append_sp", "RELEASE SAVEPOINT eventing_append_sp",
      ]
  }
}

///|
/// Return the SQL statements to prepare a fresh attempt after `UniqueViolationResolution::RetryAppend`.
pub fn PgTxContext::on_retry_prepare_sql(
  self : PgTxContext,
) -> ReadOnlyArray[String] {
  match self {
    Autocommit | CallerOwnedTxSavepoint => []
    StoreOwnedTx => ["BEGIN"]
  }
}
