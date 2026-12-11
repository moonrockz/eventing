///|
/// Unit and boundary tests for four-target `postgres_wire` codecs.

///|
test "uint64 decimal codec accepts canonical bounds and rejects invalid forms" {
  assert_eq(parse_uint64_decimal("0", field="x"), 0UL)
  assert_eq(
    parse_uint64_decimal("18446744073709551615", field="x"),
    18446744073709551615UL,
  )
  let bad : ReadOnlyArray[String] = [
    "", "01", "-1", "+1", "18446744073709551616", "abc", " 1",
  ]
  for raw in bad {
    let rejected = try {
      ignore(parse_uint64_decimal(raw, field="x"))
      false
    } catch {
      @wire.WireDecodeError::InvalidDomainValue(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "PgSql and PgQuery preserve JSONB operators, quoted literals, and comments without double escaping" {
  let raw = @sql.RawSql(
    "SELECT 'a?b', E'c\\'?d', \"col?\", $$e?f$$, $t$g?h$t$ -- ?\n/* /* ? */ */ FROM t WHERE d ? $1 AND d ?| $2 AND d ?& $3",
  )
  let prepared = raw.prepare()
  let decoded_sql = decode_pg_sql(encode_pg_sql(prepared))
  assert_eq(decoded_sql, prepared)

  let q = @sql.PgQuery::from_sql("SELECT 'literal $1 ?' FROM t WHERE a = ")
    .param(@sql.PgParam::Text("v1"))
    .sql(" AND b ? ")
    .param(@sql.PgParam::Text("k1"))
    .sql(" AND c = ")
    .param(@sql.PgParam::Bytes(b"\x01\x02\x03"))
  let blobs = @wire.BlobTable::new()
  let encoded = encode_pg_query(q, blobs)
  let decoded = decode_pg_query(encoded, blobs)
  assert_eq(decoded, q)
  assert_eq(decoded.to_pg_sql(), q.to_pg_sql())
  assert_eq(decoded.params(), q.params())
}

///|
test "decode_pg_sql rejects unescaped single '?' and decode_pg_query rejects mismatched param counts" {
  let bad_sql_rejected = try {
    ignore(decode_pg_sql(Json::string("SELECT data ? $1")))
    false
  } catch {
    @wire.WireDecodeError::InvalidDomainValue(_) => true
    _ => false
  }
  assert_true(bad_sql_rejected)

  let bad_count_rejected = try {
    ignore(
      decode_pg_query(
        @wire.obj([
          ("sql", Json::string("SELECT $1")),
          (
            "params",
            Json::array([
              @wire.tag_value("int", @wire.encode_int32(1)),
              @wire.tag_value("int", @wire.encode_int32(2)),
            ]),
          ),
        ]),
        @wire.BlobTable::new(),
      ),
    )
    false
  } catch {
    @wire.WireDecodeError::InvalidDomainValue(_) => true
    _ => false
  }
  assert_true(bad_count_rejected)
}

///|
test "SkippedGapDto enforces from <= through and Row rejects column/value length mismatch" {
  let g1 = @eventing.GlobalPosition(10L)
  let g2 = @eventing.GlobalPosition(5L)
  let gap_rejected = try {
    ignore(SkippedGapDto(from=g1, through=g2))
    false
  } catch {
    @wire.WireDecodeError::InvalidDomainValue(_) => true
    _ => false
  }
  assert_true(gap_rejected)

  let row_rejected = try {
    ignore(
      decode_db_row(
        @wire.obj([
          ("columns", Json::array([Json::string("a"), Json::string("b")])),
          ("values", Json::array([@wire.tag_unit("null")])),
        ]),
        @wire.BlobTable::new(),
      ),
    )
    false
  } catch {
    @wire.WireDecodeError::InvalidDomainValue(_) => true
    _ => false
  }
  assert_true(row_rejected)
}

///|
test "PgStoreConfigDto converts cleanly to and from @sql.PgStoreConfig" {
  let ts = @eventing.Timestamp(1733700000123L)
  let dto : PgStoreConfigDto = {
    clock_mode: ClockModeDto::Fixed(ts),
    schema: @sql.PgSchemaName("custom_schema"),
    table_prefix: @sql.TablePrefix("ev_"),
    notify_channel: Some(@sql.PgChannelName("ev_notify")),
    pool: @sql.PoolConfig(
      min_connections=2,
      max_connections=8,
      acquire_timeout=@sql.DurationMillis(15000L),
    ),
  }
  let cfg = dto.to_config(@eventing.Clock::fixed(ts))
  let roundtripped = PgStoreConfigDto::from_config(cfg, dto.clock_mode)
  assert_eq(roundtripped, dto)
  assert_eq(decode_pg_store_config_dto(encode_pg_store_config_dto(dto)), dto)
}
