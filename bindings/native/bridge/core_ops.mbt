///|
/// Core primitive validation op (`OP_CORE_VALIDATE_PRIMITIVE`) for live cross-implementation
/// Scala <-> MoonBit parity tests across all 15 core domain primitives (plus adapter primitives).

///|
const OP_CORE_VALIDATE_PRIMITIVE : UInt32 = 1U

///|
const OP_HANDLE_CLOSE : UInt32 = 2U

///|
fn handle_validate_primitive(json_text : String) -> @wire.WireReply {
  let root = @wire.parse_json(json_text) catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let map = @wire.expect_object(root, context="ValidatePrimitiveRequest") catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let kind = @wire.expect_string(
    @wire.require_field(map, "kind") catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    },
    field="kind",
  ) catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let value = @wire.require_field(map, "value") catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  match kind {
    "streamId" => {
      let s = @wire.expect_string(value, field="streamId") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.StreamId(s) catch {
        err => return @wire.WireReply::err(@wire.encode_stream_id_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "streamType" => {
      let s = @wire.expect_string(value, field="streamType") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.StreamType(s) catch {
        err => return @wire.WireReply::err(@wire.encode_stream_type_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "eventId" => {
      let s = @wire.expect_string(value, field="eventId") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.EventId(s) catch {
        err => return @wire.WireReply::err(@wire.encode_event_id_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "eventType" => {
      let s = @wire.expect_string(value, field="eventType") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.EventType(s) catch {
        err => return @wire.WireReply::err(@wire.encode_event_type_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "contentType" => {
      let s = @wire.expect_string(value, field="contentType") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.ContentType(s) catch {
        err => return @wire.WireReply::err(@wire.encode_content_type_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "correlationId" => {
      let s = @wire.expect_string(value, field="correlationId") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.CorrelationId(s) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_correlation_id_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "causationId" => {
      let s = @wire.expect_string(value, field="causationId") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.CausationId(s) catch {
        err => return @wire.WireReply::err(@wire.encode_causation_id_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "projectionName" => {
      let s = @wire.expect_string(value, field="projectionName") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.ProjectionName(s) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_projection_name_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "streamVersion" => {
      let n = @wire.expect_int64(value, field="streamVersion") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.StreamVersion(n) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_stream_version_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int64(v.to_int64()))
    }
    "globalPosition" => {
      let n = @wire.expect_int64(value, field="globalPosition") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.GlobalPosition(n) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_global_position_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int64(v.to_int64()))
    }
    "snapshotVersion" => {
      let n = @wire.expect_int64(value, field="snapshotVersion") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.SnapshotVersion(n) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_snapshot_version_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int64(v.to_int64()))
    }
    "schemaVersion" => {
      let n = @wire.expect_int32(value, field="schemaVersion") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.SchemaVersion(n) catch {
        err =>
          return @wire.WireReply::err(@wire.encode_schema_version_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.to_int()))
    }
    "batchSize" => {
      let n = @wire.expect_int32(value, field="batchSize") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.BatchSize(n) catch {
        err => return @wire.WireReply::err(@wire.encode_batch_size_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.to_int()))
    }
    "retryPolicy" => {
      let n = @wire.expect_int32(value, field="maxAttempts") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.RetryPolicy(max_attempts=n) catch {
        err => return @wire.WireReply::err(@wire.encode_retry_policy_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.max_attempts()))
    }
    "timestamp" => {
      let n = @wire.expect_int64(value, field="timestamp") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing.Timestamp(n) catch {
        err => return @wire.WireReply::err(@wire.encode_timestamp_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int64(v.epoch_millis()))
    }
    "jsonlRootDir" => {
      let s = @wire.expect_string(value, field="jsonlRootDir") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @jsonl_core.JsonlRootDir(s) catch {
        err => return @wire.WireReply::err(@jsonl_wire.encode_config_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "lockTimeout" => {
      let n = @wire.expect_int32(value, field="lockTimeout") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @jsonl_core.LockTimeout(n) catch {
        err => return @wire.WireReply::err(@jsonl_wire.encode_config_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.millis()))
    }
    "staleLockTtl" => {
      let n = @wire.expect_int32(value, field="staleLockTtl") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @jsonl_core.StaleLockTtl(n) catch {
        err => return @wire.WireReply::err(@jsonl_wire.encode_config_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.millis()))
    }
    "sqliteFilePath" => {
      let s = @wire.expect_string(value, field="sqliteFilePath") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing_sqlite.SqliteFilePath(s) catch {
        err =>
          return @wire.WireReply::err(@sqlite_wire.encode_config_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "busyTimeout" => {
      let n = @wire.expect_int32(value, field="busyTimeout") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @eventing_sqlite.BusyTimeout(n) catch {
        err =>
          return @wire.WireReply::err(@sqlite_wire.encode_config_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int32(v.millis()))
    }
    "pgSchemaName" => {
      let s = @wire.expect_string(value, field="pgSchemaName") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.PgSchemaName(s) catch {
        err => return @wire.WireReply::err(@pg_wire.encode_pg_config_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "tablePrefix" => {
      let s = @wire.expect_string(value, field="tablePrefix") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.TablePrefix(s) catch {
        err => return @wire.WireReply::err(@pg_wire.encode_pg_config_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "pgChannelName" => {
      let s = @wire.expect_string(value, field="pgChannelName") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.PgChannelName(s) catch {
        err => return @wire.WireReply::err(@pg_wire.encode_pg_config_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "durationMillis" => {
      let n = @wire.expect_int64(value, field="durationMillis") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.DurationMillis(n) catch {
        err => return @wire.WireReply::err(@pg_wire.encode_pg_config_error(err))
      }
      @wire.WireReply::ok(@wire.encode_int64(v.millis()))
    }
    "sqlState" => {
      let s = @wire.expect_string(value, field="sqlState") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.SqlState(s) catch {
        err => return @wire.WireReply::err(@pg_wire.encode_sql_state_error(err))
      }
      @wire.WireReply::ok(Json::string(v.as_string()))
    }
    "pgXid8" => {
      let s = @wire.expect_string(value, field="pgXid8") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
      let v = @sql.PgXid8::parse(s) catch {
        err =>
          return @wire.WireReply::err(@pg_wire.encode_pg_snapshot_error(err))
      }
      @wire.WireReply::ok(@pg_wire.encode_pg_xid8(v))
    }
    _ =>
      @wire.WireReply::err(
        @wire.encode_wire_decode_error(
          @wire.WireDecodeError::InvalidVariant(
            context="PrimitiveKind",
            tag=kind,
          ),
        ),
      )
  }
}
