///|
test "PgSchemaLayout builds Marten-inspired qualified identifiers for custom schema and prefix" {
  let config = @sql.PgStoreConfig(
      clock=@eventing.Clock::fixed(@eventing.Timestamp::zero()),
    )
    .with_schema(@sql.PgSchemaName("banking"))
    .with_table_prefix(@sql.TablePrefix::default_prefix())
  let layout = @sql.PgSchemaLayout::from_config(config)
  assert_eq(layout.streams_table(), "\"banking\".\"eventing_streams\"")
  assert_eq(layout.events_table(), "\"banking\".\"eventing_events\"")
  assert_eq(
    layout.event_progression_table(),
    "\"banking\".\"eventing_event_progression\"",
  )
  assert_eq(layout.snapshots_table(), "\"banking\".\"eventing_snapshots\"")
  assert_eq(
    layout.append_events_function(),
    "\"banking\".\"eventing_append_events\"",
  )
  assert_eq(layout.streams_type_index_name(), "idx_eventing_streams_type")
}

///|
test "PgSchemaLayout supports TablePrefix::none and max-length 45-byte prefix within 63-byte limit" {
  let no_prefix = @sql.PgSchemaLayout(
    schema=@sql.PgSchemaName("banking"),
    table_prefix=@sql.TablePrefix::none(),
  )
  assert_eq(no_prefix.streams_table(), "\"banking\".\"streams\"")
  assert_eq(no_prefix.events_table(), "\"banking\".\"events\"")
  assert_eq(
    no_prefix.event_progression_table(),
    "\"banking\".\"event_progression\"",
  )
  assert_eq(no_prefix.snapshots_table(), "\"banking\".\"snapshots\"")
  assert_eq(no_prefix.append_events_function(), "\"banking\".\"append_events\"")
  assert_eq(no_prefix.streams_type_index_name(), "idx_streams_type")
  let max_p = @sql.TablePrefix("p" + repeat_char('a', 44))
  let max_layout = @sql.PgSchemaLayout(
    schema=@sql.PgSchemaName("s" + repeat_char('b', 62)),
    table_prefix=max_p,
  )
  assert_true(max_layout.streams_table_name().length() <= 63)
  assert_true(max_layout.events_table_name().length() <= 63)
  assert_true(max_layout.event_progression_table_name().length() <= 63)
  assert_true(max_layout.snapshots_table_name().length() <= 63)
  assert_true(max_layout.append_events_function_name().length() <= 63)
  assert_true(max_layout.streams_type_index_name().length() <= 63)
}

///|
test "PgSchemaLayout DDL statements are idempotent and contain required constraints and routine clauses" {
  let layout = @sql.PgSchemaLayout(
    schema=@sql.PgSchemaName("banking"),
    table_prefix=@sql.TablePrefix::default_prefix(),
  )
  let statements = layout.bootstrap_statements()
  assert_eq(statements.length(), 7)
  assert_eq(statements[0], "CREATE SCHEMA IF NOT EXISTS \"banking\"")
  assert_true(
    statements[1].contains(
      "CREATE TABLE IF NOT EXISTS \"banking\".\"eventing_streams\"",
    ),
  )
  assert_true(
    statements[1].contains("is_archived   BOOLEAN NOT NULL DEFAULT FALSE"),
  )
  assert_true(
    statements[2].contains(
      "CREATE TABLE IF NOT EXISTS \"banking\".\"eventing_events\"",
    ),
  )
  assert_true(statements[2].contains("seq_id          BIGSERIAL PRIMARY KEY"))
  assert_true(
    statements[2].contains(
      "REFERENCES \"banking\".\"eventing_streams\"(stream_id)",
    ),
  )
  assert_true(
    statements[2].contains(
      "CONSTRAINT \"uq_eventing_events_stream_version\" UNIQUE (stream_id, stream_version)",
    ),
  )
  assert_true(
    statements[2].contains(
      "CONSTRAINT \"uq_eventing_events_event_id\" UNIQUE (event_id)",
    ),
  )
  assert_true(
    statements[2].contains(
      "CHECK (payload_kind IN ('jsonb', 'json_raw', 'binary'))",
    ),
  )
  assert_true(
    statements[2].contains("CONSTRAINT \"ck_eventing_events_payload\" CHECK"),
  )
  assert_true(statements[2].contains("metadata_raw    BYTEA NULL"))
  assert_true(
    statements[3].contains(
      "CREATE INDEX IF NOT EXISTS \"idx_eventing_streams_type\"",
    ),
  )
  assert_true(statements[3].contains("WHERE stream_type IS NOT NULL"))
  assert_true(
    statements[4].contains(
      "CREATE TABLE IF NOT EXISTS \"banking\".\"eventing_event_progression\"",
    ),
  )
  assert_true(
    statements[5].contains(
      "CREATE TABLE IF NOT EXISTS \"banking\".\"eventing_snapshots\"",
    ),
  )
  assert_true(
    statements[5].contains("CONSTRAINT \"ck_eventing_snapshots_payload\" CHECK"),
  )
  assert_true(
    statements[6].contains(
      "CREATE OR REPLACE FUNCTION \"banking\".\"eventing_append_events\"",
    ),
  )
  assert_true(statements[6].contains("ON CONFLICT (stream_id) DO NOTHING"))
  assert_true(statements[6].contains("FOR UPDATE"))
  assert_true(statements[6].contains("'invalid_stream_type'::TEXT"))
  assert_true(statements[6].contains("WHERE e.event_id = ANY(p_event_ids)"))
  assert_true(statements[6].contains("PERFORM pg_current_xact_id();"))
  assert_true(statements[6].contains("RETURNING seq_id, stream_version"))
  assert_true(statements[6].contains("out_stream_type TEXT"))
  assert_true(statements[6].contains("PERFORM pg_notify("))
  assert_true(
    layout
    .drop_append_events_function_sql()
    .has_prefix(
      "DROP FUNCTION IF EXISTS \"banking\".\"eventing_append_events\"(",
    ),
  )
  // Bootstrap DDL statements contain no unquoted `?` operators.
  for stmt in statements {
    assert_eq(@sql.escape_jsonb_operators(stmt), stmt)
  }
}
