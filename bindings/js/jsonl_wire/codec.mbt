///|
pub fn encode_config_error(err : @jsonl_core.JsonlConfigError) -> Json {
  match err {
    EmptyRootDir => @wire.tag_unit("emptyRootDir")
    InvalidRootDirWhitespace(input~) =>
      @wire.tag_value(
        "invalidRootDirWhitespace",
        @wire.obj([("input", Json::string(input))]),
      )
    InvalidRootDirControlChar(input~) =>
      @wire.tag_value(
        "invalidRootDirControlChar",
        @wire.obj([("input", Json::string(input))]),
      )
    NegativeLockTimeout(millis~) =>
      @wire.tag_value(
        "negativeLockTimeout",
        @wire.obj([("millis", @wire.encode_int32(millis))]),
      )
    LockTimeoutTooLarge(millis~, max_millis~) =>
      @wire.tag_value(
        "lockTimeoutTooLarge",
        @wire.obj([
          ("millis", @wire.encode_int32(millis)),
          ("maxMillis", @wire.encode_int32(max_millis)),
        ]),
      )
    StaleLockTtlTooSmall(millis~, min_millis~) =>
      @wire.tag_value(
        "staleLockTtlTooSmall",
        @wire.obj([
          ("millis", @wire.encode_int32(millis)),
          ("minMillis", @wire.encode_int32(min_millis)),
        ]),
      )
    StaleLockTtlTooLarge(millis~, max_millis~) =>
      @wire.tag_value(
        "staleLockTtlTooLarge",
        @wire.obj([
          ("millis", @wire.encode_int32(millis)),
          ("maxMillis", @wire.encode_int32(max_millis)),
        ]),
      )
  }
}

///|
pub fn encode_layout(layout : @jsonl_core.JsonlLayout) -> Json {
  match layout {
    SingleLog => @wire.tag_unit("singleLog")
    PerStream => @wire.tag_unit("perStream")
  }
}

///|
pub fn decode_layout(
  value : Json,
) -> @jsonl_core.JsonlLayout raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="JsonlLayout")
  @wire.expect_unit_payload(payload, context="JsonlLayout.\{tag}")
  match tag {
    "singleLog" => @jsonl_core.JsonlLayout::SingleLog
    "perStream" => @jsonl_core.JsonlLayout::PerStream
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="JsonlLayout", tag~)
  }
}

///|
pub fn encode_sync_policy(sync : @jsonl_core.SyncPolicy) -> Json {
  match sync {
    NoSync => @wire.tag_unit("noSync")
    Data => @wire.tag_unit("data")
    Full => @wire.tag_unit("full")
  }
}

///|
pub fn decode_sync_policy(
  value : Json,
) -> @jsonl_core.SyncPolicy raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="SyncPolicy")
  @wire.expect_unit_payload(payload, context="SyncPolicy.\{tag}")
  match tag {
    "noSync" => @jsonl_core.SyncPolicy::NoSync
    "data" => @jsonl_core.SyncPolicy::Data
    "full" => @jsonl_core.SyncPolicy::Full
    _ => raise @wire.WireDecodeError::InvalidVariant(context="SyncPolicy", tag~)
  }
}

///|
pub fn encode_recovery_policy(policy : @jsonl_core.RecoveryPolicy) -> Json {
  match policy {
    RepairTornTail => @wire.tag_unit("repairTornTail")
    Strict => @wire.tag_unit("strict")
  }
}

///|
pub fn decode_recovery_policy(
  value : Json,
) -> @jsonl_core.RecoveryPolicy raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="RecoveryPolicy")
  @wire.expect_unit_payload(payload, context="RecoveryPolicy.\{tag}")
  match tag {
    "repairTornTail" => @jsonl_core.RecoveryPolicy::RepairTornTail
    "strict" => @jsonl_core.RecoveryPolicy::Strict
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="RecoveryPolicy",
        tag~,
      )
  }
}

///|
pub fn encode_open_error(err : @jsonl_core.JsonlOpenError) -> Json {
  match err {
    LayoutMismatch(expected~, found~) =>
      @wire.tag_value(
        "layoutMismatch",
        @wire.obj([
          ("expected", encode_layout(expected)),
          ("found", encode_layout(found)),
        ]),
      )
    UnsupportedFormatVersion(found~, max_supported~) =>
      @wire.tag_value(
        "unsupportedFormatVersion",
        @wire.obj([
          ("found", @wire.encode_int32(found)),
          ("maxSupported", @wire.encode_int32(max_supported)),
        ]),
      )
    CorruptManifest(reason~) =>
      @wire.tag_value(
        "corruptManifest",
        @wire.obj([("reason", Json::string(reason))]),
      )
    CorruptLog(path~, reason~) =>
      @wire.tag_value(
        "corruptLog",
        @wire.obj([
          ("path", Json::string(path.as_string())),
          ("reason", Json::string(reason)),
        ]),
      )
    LockTimeoutExceeded(lock_path~, timeout~) =>
      @wire.tag_value(
        "lockTimeoutExceeded",
        @wire.obj([
          ("lockPath", Json::string(lock_path.as_string())),
          ("timeoutMillis", @wire.encode_int32(timeout.millis())),
        ]),
      )
    IoError(reason~) =>
      @wire.tag_value("ioError", @wire.obj([("reason", Json::string(reason))]))
  }
}
