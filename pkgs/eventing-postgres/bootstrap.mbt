///|
/// Idempotent PostgreSQL schema initializer for `moonrockz/eventing-postgres`.
///
/// Runs all Marten-inspired DDL statements (`CREATE SCHEMA IF NOT EXISTS`, `streams`, `events`,
/// `streams` partial type index, `event_progression`, `snapshots`, and `append_events` routine)
/// inside a single transaction serialized by `pg_advisory_xact_lock` so concurrent startups never
/// race on DDL and existing data remains untouched.
pub struct PgSchemaBootstrap {
  priv layout : @sql.PgSchemaLayout
}

///|
/// Construct a `PgSchemaBootstrap` bound to a validated `@sql.PgSchemaLayout`.
pub fn PgSchemaBootstrap::PgSchemaBootstrap(
  layout : @sql.PgSchemaLayout,
) -> PgSchemaBootstrap {
  PgSchemaBootstrap::{ layout, }
}

///|
/// Return the `@sql.PgSchemaLayout` managed by this bootstrap handle.
pub fn PgSchemaBootstrap::layout(
  self : PgSchemaBootstrap,
) -> @sql.PgSchemaLayout {
  self.layout
}

///|
/// Roll back an active PostgreSQL transaction quietly during failure recovery.
async fn rollback_quietly(conn : @moonpostgres.PgConn) -> Unit noraise {
  @async.protect_from_cancel(() => conn.rollback() catch { _ => () }) catch {
    _ => ()
  }
}

///|
/// Run idempotent DDL bootstrap statements for `layout` on a single connection inside a
/// transaction guarded by `pg_advisory_xact_lock`.
async fn ensure_layout_on_conn(
  conn : @moonpostgres.PgConn,
  layout : @sql.PgSchemaLayout,
) -> Unit raise @eventing.EventStoreError {
  conn.begin() catch {
    err => raise db_error_to_storage_error(err)
  }
  try {
    ignore(
      conn.query("SELECT pg_advisory_xact_lock($1::bigint)", [
        @moondb.Value::Int64(layout.bootstrap_lock_key().to_int64()),
      ]),
    )
    for stmt in layout.bootstrap_statements() {
      ignore(conn.execute(stmt, []))
    }
    conn.commit()
  } catch {
    err => {
      rollback_quietly(conn)
      raise db_error_to_storage_error(err)
    }
  }
}

///|
/// Idempotently initialize the PostgreSQL schema, tables, constraints, indexes, and
/// `append_events` routine configured by `config`.
pub async fn PgSchemaBootstrap::ensure_schema(
  pool : PgPool,
  config : @sql.PgStoreConfig,
) -> Unit raise @eventing.EventStoreError {
  let layout = @sql.PgSchemaLayout::from_config(config)
  PgSchemaBootstrap::ensure_layout(pool, layout)
}

///|
/// Idempotently initialize the PostgreSQL schema objects described by `layout`.
pub async fn PgSchemaBootstrap::ensure_layout(
  pool : PgPool,
  layout : @sql.PgSchemaLayout,
) -> Unit raise @eventing.EventStoreError {
  pool.with_conn(conn => ensure_layout_on_conn(conn, layout))
}

///|
/// Idempotently initialize this bootstrap instance's layout against `pool`.
pub async fn PgSchemaBootstrap::run(
  self : PgSchemaBootstrap,
  pool : PgPool,
) -> Unit raise @eventing.EventStoreError {
  PgSchemaBootstrap::ensure_layout(pool, self.layout)
}
