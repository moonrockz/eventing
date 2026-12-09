///|
pub fn encode_config_error(err : @idb_core.IndexedDbConfigError) -> Json {
  match err {
    EmptyName(field~) =>
      @wire.tag_value("emptyName", @wire.obj([("field", Json::string(field))]))
    ControlCharacter(field~, input~) =>
      @wire.tag_value(
        "controlCharacter",
        @wire.obj([
          ("field", Json::string(field)),
          ("input", Json::string(input)),
        ]),
      )
    ReservedStoreName(name~) =>
      @wire.tag_value(
        "reservedStoreName",
        @wire.obj([("name", Json::string(name))]),
      )
    InvalidSchemaVersion(value~) =>
      @wire.tag_value(
        "invalidSchemaVersion",
        @wire.obj([("value", @wire.encode_int64(value))]),
      )
    DuplicateStoreName(name~) =>
      @wire.tag_value(
        "duplicateStoreName",
        @wire.obj([("name", Json::string(name))]),
      )
  }
}

///|
pub fn encode_open_error(err : @idb_core.IndexedDbOpenError) -> Json {
  match err {
    Unavailable(reason~) =>
      @wire.tag_value(
        "unavailable",
        @wire.obj([("reason", Json::string(reason))]),
      )
    UnsupportedSchemaVersion(found~, max_supported~) =>
      @wire.tag_value(
        "unsupportedSchemaVersion",
        @wire.obj([
          ("found", @wire.encode_int32(found)),
          ("maxSupported", @wire.encode_int32(max_supported)),
        ]),
      )
    VersionTooLow(requested~, existing~) =>
      @wire.tag_value(
        "versionTooLow",
        @wire.obj([
          ("requested", @wire.encode_int64(requested)),
          ("existing", @wire.encode_int64(existing)),
        ]),
      )
    Blocked(reason~) =>
      @wire.tag_value("blocked", @wire.obj([("reason", Json::string(reason))]))
    UpgradeAborted(reason~) =>
      @wire.tag_value(
        "upgradeAborted",
        @wire.obj([("reason", Json::string(reason))]),
      )
    MissingProjectionStore(name~) =>
      @wire.tag_value(
        "missingProjectionStore",
        @wire.obj([("name", Json::string(name.as_string()))]),
      )
    MissingEventingStores(reason~) =>
      @wire.tag_value(
        "missingEventingStores",
        @wire.obj([("reason", Json::string(reason))]),
      )
    StorageError(reason~) =>
      @wire.tag_value(
        "storageError",
        @wire.obj([("reason", Json::string(reason))]),
      )
  }
}

///|
pub fn encode_durability(d : @idb_core.IdbDurability) -> Json {
  match d {
    Strict => @wire.tag_unit("strict")
    Relaxed => @wire.tag_unit("relaxed")
    Default => @wire.tag_unit("default")
  }
}

///|
pub fn decode_durability(
  value : Json,
) -> @idb_core.IdbDurability raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="IdbDurability")
  @wire.expect_unit_payload(payload, context="IdbDurability.\{tag}")
  match tag {
    "strict" => @idb_core.IdbDurability::Strict
    "relaxed" => @idb_core.IdbDurability::Relaxed
    "default" => @idb_core.IdbDurability::Default
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="IdbDurability", tag~)
  }
}

///|
pub fn encode_close_reason(reason : @idb_core.IndexedDbCloseReason) -> Json {
  match reason {
    Explicit => @wire.tag_unit("explicit")
    VersionChange => @wire.tag_unit("versionChange")
    Abnormal => @wire.tag_unit("abnormal")
  }
}

///|
pub fn encode_projection_value(
  value : @idb_core.IdbProjectionValue,
  blobs : @wire.BlobTable,
) -> Json {
  match value {
    Json(j) => @wire.tag_value("json", @wire.clone_json(j))
    Binary(bytes) => {
      let blob_index = blobs.push(bytes)
      @wire.tag_value(
        "binary",
        @wire.obj([("blobIndex", @wire.encode_int32(blob_index))]),
      )
    }
  }
}

///|
pub fn decode_projection_value(
  value : Json,
  blobs : @wire.BlobTable,
) -> @idb_core.IdbProjectionValue raise @wire.WireDecodeError {
  let (tag, inner) = @wire.expect_tagged(value, context="IdbProjectionValue")
  match tag {
    "json" => @idb_core.IdbProjectionValue::Json(@wire.clone_json(inner))
    "binary" => {
      let map = @wire.expect_object(inner, context="IdbProjectionValue.binary")
      let blob_index = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @idb_core.IdbProjectionValue::Binary(blobs.get(blob_index))
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="IdbProjectionValue",
        tag~,
      )
  }
}

///|
pub fn decode_projection_key(
  value : Json,
) -> @idb_core.IdbProjectionKey raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="IdbProjectionKey")
  let store_raw = @wire.expect_string(
    @wire.require_field(map, "store"),
    field="store",
  )
  let store = @idb_core.ObjectStoreName(store_raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="store",
        reason=Debug::to_repr(err).to_string(),
      )
  }
  let key = @wire.expect_string(@wire.require_field(map, "key"), field="key")
  @idb_core.IdbProjectionKey(store~, key~)
}

///|
pub fn encode_projection_op(
  op : @idb_core.IdbProjectionOp,
  blobs : @wire.BlobTable,
) -> Json {
  match op {
    Put(store~, key~, value~) =>
      @wire.tag_value(
        "put",
        @wire.obj([
          ("store", Json::string(store.as_string())),
          ("key", Json::string(key)),
          ("value", encode_projection_value(value, blobs)),
        ]),
      )
    Delete(store~, key~) =>
      @wire.tag_value(
        "delete",
        @wire.obj([
          ("store", Json::string(store.as_string())),
          ("key", Json::string(key)),
        ]),
      )
  }
}

///|
pub fn decode_projection_op(
  value : Json,
  blobs : @wire.BlobTable,
) -> @idb_core.IdbProjectionOp raise @wire.WireDecodeError {
  let (tag, inner) = @wire.expect_tagged(value, context="IdbProjectionOp")
  let map = @wire.expect_object(inner, context="IdbProjectionOp.\{tag}")
  let store_raw = @wire.expect_string(
    @wire.require_field(map, "store"),
    field="store",
  )
  let store = @idb_core.ObjectStoreName(store_raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="store",
        reason=Debug::to_repr(err).to_string(),
      )
  }
  let key = @wire.expect_string(@wire.require_field(map, "key"), field="key")
  match tag {
    "put" => {
      let val = decode_projection_value(
        @wire.require_field(map, "value"),
        blobs,
      )
      @idb_core.IdbProjectionOp::Put(store~, key~, value=val)
    }
    "delete" => @idb_core.IdbProjectionOp::Delete(store~, key~)
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="IdbProjectionOp",
        tag~,
      )
  }
}

///|
pub fn encode_commit_notification(note : @idb_core.CommitNotification) -> Json {
  let fields : Array[(String, Json)] = [
    ("database", Json::string(note.database().as_string())),
    ("streamId", Json::string(note.stream_id().as_string())),
  ]
  if note.stream_type() is Some(st) {
    fields.push(("streamType", Json::string(st.as_string())))
  }
  fields.push(
    ("firstPosition", @wire.encode_int64(note.first_position().to_int64())),
  )
  fields.push(
    ("lastPosition", @wire.encode_int64(note.last_position().to_int64())),
  )
  fields.push(
    ("streamVersion", @wire.encode_int64(note.stream_version().to_int64())),
  )
  @wire.obj(fields)
}
