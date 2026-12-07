///|
/// Map a driver `@moondb.ErrorKind` into the pure four-target `@sql.PgErrorKind`.
fn map_error_kind(kind : @moondb.ErrorKind) -> @sql.PgErrorKind {
  match kind {
    @moondb.ErrorKind::Interface => @sql.PgErrorKind::Interface
    @moondb.ErrorKind::Database => @sql.PgErrorKind::Database
    @moondb.ErrorKind::Data => @sql.PgErrorKind::Data
    @moondb.ErrorKind::Operational => @sql.PgErrorKind::Operational
    @moondb.ErrorKind::Integrity => @sql.PgErrorKind::Integrity
    @moondb.ErrorKind::Programming => @sql.PgErrorKind::Programming
    @moondb.ErrorKind::Internal => @sql.PgErrorKind::Internal
    @moondb.ErrorKind::NotSupported => @sql.PgErrorKind::NotSupported
  }
}

///|
/// Classify a `@moondb.DbError` using structured server fields only (`kind`, `sqlstate`, `code`).
///
/// Never inspects free-form error message text. Returns `None` for non-server transport/driver errors.
pub fn classify_db_error(err : @moondb.DbError) -> @sql.PgErrorClass? {
  match err {
    @moondb.DbError::Server(detail) => {
      let info = @sql.PgServerErrorInfo::from_raw(
        kind=map_error_kind(detail.kind),
        sqlstate=detail.sqlstate,
        vendor_code=detail.code,
      )
      Some(@sql.classify_server_error(info))
    }
    _ => None
  }
}

///|
/// Return whether `err` is the exact `moonpostgres` structured PostgreSQL `UNIQUE` violation
/// (`DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, `code == None`).
fn is_pg_unique_violation(err : @moondb.DbError) -> Bool {
  classify_db_error(err) == Some(@sql.PgErrorClass::UniqueViolation)
}

///|
/// Convert a `@moondb.DbError` into `@eventing.EventStoreError::StorageError` preserving
/// structured diagnostic metadata.
fn db_error_to_storage_error(
  err : @moondb.DbError,
) -> @eventing.EventStoreError {
  match err {
    @moondb.DbError::Server(detail) => {
      let state = detail.sqlstate.unwrap_or("none")
      let code_text = match detail.code {
        Some(c) => c.to_string()
        None => "none"
      }
      @eventing.EventStoreError::StorageError(
        reason="PostgreSQL server error (kind=\{detail.kind.to_string()}, sqlstate=\{state}, code=\{code_text}): \{detail.message}",
      )
    }
    @moondb.DbError::ConnectError(msg) =>
      @eventing.EventStoreError::StorageError(
        reason="PostgreSQL connection error: \{msg}",
      )
    @moondb.DbError::QueryError(msg) =>
      @eventing.EventStoreError::StorageError(
        reason="PostgreSQL query error: \{msg}",
      )
    @moondb.DbError::TypeError(msg) =>
      @eventing.EventStoreError::StorageError(
        reason="PostgreSQL row type decode error: \{msg}",
      )
    @moondb.DbError::Closed =>
      @eventing.EventStoreError::StorageError(
        reason="PostgreSQL connection or pool is closed",
      )
  }
}

///|
/// Convert a pure `@sql.PgParam` bind value into a driver `@moondb.Value`.
fn pg_param_to_db_value(param : @sql.PgParam) -> @moondb.Value {
  match param {
    @sql.PgParam::Null => @moondb.Value::Null
    @sql.PgParam::Bool(b) => @moondb.Value::Bool(b)
    @sql.PgParam::Int(n) => @moondb.Value::Int(n)
    @sql.PgParam::Int64(n) => @moondb.Value::Int64(n)
    @sql.PgParam::Double(d) => @moondb.Value::Double(d)
    @sql.PgParam::Text(s) => @moondb.Value::Text(s)
    @sql.PgParam::Bytes(b) => @moondb.Value::Blob(b)
    @sql.PgParam::Json(j) => @moondb.Value::Json(j.stringify())
    @sql.PgParam::Array(items) => {
      let out : Array[@moondb.Value] = Array(capacity=items.length())
      for item in items {
        out.push(pg_param_to_db_value(item))
      }
      @moondb.Value::Array(out)
    }
  }
}

///|
/// Prepare SQL text and bound `@moondb.Value` array from a prepared `@sql.PgSql` and typed
/// `@sql.PgParam` array for `moonpostgres`.
///
/// `moonpostgres` runs `translate_placeholders` (turning `??` -> `?`) only on the extended query
/// protocol when `params` is non-empty; when `params` is empty, `moonpostgres` uses the simple
/// query protocol verbatim, so this helper unescapes `??` -> `?` before sending parameterless SQL.
fn prepare_pg_sql_for_driver(
  pg_sql : @sql.PgSql,
  raw_params : ReadOnlyArray[@sql.PgParam],
) -> (String, Array[@moondb.Value]) {
  let sql_text = pg_sql.as_string()
  if raw_params.is_empty() {
    (@moonpostgres.translate_placeholders(sql_text), [])
  } else {
    let params : Array[@moondb.Value] = Array(capacity=raw_params.length())
    for p in raw_params {
      params.push(pg_param_to_db_value(p))
    }
    (sql_text, params)
  }
}

///|
/// Prepare SQL text and bound `@moondb.Value` array from a `@sql.PgQuery` for `moonpostgres`.
fn prepare_pg_query_for_driver(
  query : @sql.PgQuery,
) -> (String, Array[@moondb.Value]) {
  prepare_pg_sql_for_driver(query.to_pg_sql(), query.params())
}

///|
/// Prepare caller-authored `@sql.RawSql` using `$1`/`$2` positional parameters and native JSONB
/// `?`/`?|`/`?&` existence operators for `moonpostgres` via `@sql.RawSql::prepare`.
fn prepare_raw_sql_for_driver(
  sql : @sql.RawSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> (String, Array[@moondb.Value]) {
  prepare_pg_sql_for_driver(sql.prepare(), params)
}
