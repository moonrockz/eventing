///|
/// Encode a `@journal.GitError` as an externally tagged camelCase JSON object.
pub fn encode_git_error(err : @journal.GitError) -> Json {
  match err {
    InvalidBranch(value) =>
      @wire.tag_value(
        "invalidBranch",
        @wire.obj([("value", Json::string(value))]),
      )
    InvalidAttempts(count) =>
      @wire.tag_value(
        "invalidAttempts",
        @wire.obj([("count", @wire.encode_int32(count))]),
      )
    CommandFailed(command, code) =>
      @wire.tag_value(
        "commandFailed",
        @wire.obj([
          ("command", Json::string(command)),
          ("code", @wire.encode_int32(code)),
        ]),
      )
    InvalidObject(kind) =>
      @wire.tag_value(
        "invalidObject",
        @wire.obj([("kind", Json::string(kind))]),
      )
    LocalContention => @wire.tag_unit("localContention")
    HistoryReplaced => @wire.tag_unit("historyReplaced")
  }
}

///|
/// Encode a `@journal.JournalError` as an externally tagged camelCase JSON object.
pub fn encode_journal_error(err : @journal.JournalError) -> Json {
  match err {
    EmptyBatch => @wire.tag_unit("emptyBatch")
    LimitExceeded(kind) =>
      @wire.tag_value(
        "limitExceeded",
        @wire.obj([("kind", Json::string(kind))]),
      )
    InvalidRecord(kind) =>
      @wire.tag_value(
        "invalidRecord",
        @wire.obj([("kind", Json::string(kind))]),
      )
    IdentityConflict(id) =>
      @wire.tag_value("identityConflict", @wire.obj([("id", Json::string(id))]))
    ChangedPrefix(stream) =>
      @wire.tag_value(
        "changedPrefix",
        @wire.obj([("streamId", Json::string(stream.as_string()))]),
      )
    Diverged => @wire.tag_unit("diverged")
  }
}

///|
fn encode_id_err(
  empty : String?,
  ws : String?,
  ctrl : String?,
  too_long : (String, Int32, Int32)?,
) -> Json {
  match (empty, ws, ctrl, too_long) {
    (Some(input), _, _, _) =>
      @wire.tag_value("empty", @wire.obj([("input", Json::string(input))]))
    (_, Some(input), _, _) =>
      @wire.tag_value(
        "surroundingWhitespace",
        @wire.obj([("input", Json::string(input))]),
      )
    (_, _, Some(input), _) =>
      @wire.tag_value(
        "controlCharacter",
        @wire.obj([("input", Json::string(input))]),
      )
    (_, _, _, Some((input, max_length, actual_length))) =>
      @wire.tag_value(
        "tooLong",
        @wire.obj([
          ("input", Json::string(input)),
          ("maxLength", @wire.encode_int32(max_length)),
          ("actualLength", @wire.encode_int32(actual_length)),
        ]),
      )
    _ => @wire.tag_value("empty", @wire.obj([("input", Json::string(""))]))
  }
}

///|
/// Encode a `@github.GitHubError` as an externally tagged camelCase JSON object.
/// Never includes secret token text.
pub fn encode_github_error(err : @github.GitHubError) -> Json {
  match err {
    InvalidOwner(value) =>
      @wire.tag_value(
        "invalidOwner",
        @wire.obj([("value", Json::string(value))]),
      )
    InvalidRepo(value) =>
      @wire.tag_value(
        "invalidRepo",
        @wire.obj([("value", Json::string(value))]),
      )
    InvalidToken => @wire.tag_unit("invalidToken")
    InvalidApiBase(value) =>
      @wire.tag_value(
        "invalidApiBase",
        @wire.obj([("value", Json::string(value))]),
      )
    InvalidUserAgent(value) =>
      @wire.tag_value(
        "invalidUserAgent",
        @wire.obj([("value", Json::string(value))]),
      )
  }
}

///|
/// Encode a `@browser_core.BrowserStoreError` as an externally tagged camelCase JSON object.
pub fn encode_browser_store_error(
  err : @browser_core.BrowserStoreError,
) -> Json {
  match err {
    InvalidDatabaseName(value) =>
      @wire.tag_value(
        "invalidDatabaseName",
        @wire.obj([("value", Json::string(value))]),
      )
    InvalidChannelName(value) =>
      @wire.tag_value(
        "invalidChannelName",
        @wire.obj([("value", Json::string(value))]),
      )
    Unavailable(reason) =>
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
    Closed(reason) =>
      @wire.tag_value("closed", @wire.obj([("reason", Json::string(reason))]))
    StorageError(reason) =>
      @wire.tag_value(
        "storageError",
        @wire.obj([("reason", Json::string(reason))]),
      )
  }
}

///|
/// Encode any Git journal, GitHub config, browser store, core primitive, or wire decode error into an externally tagged JSON error.
pub fn encode_any_error(err : Error) -> Json {
  match err {
    @browser_core.BrowserStoreError::InvalidDatabaseName(value) =>
      encode_browser_store_error(InvalidDatabaseName(value))
    @browser_core.BrowserStoreError::InvalidChannelName(value) =>
      encode_browser_store_error(InvalidChannelName(value))
    @browser_core.BrowserStoreError::Unavailable(reason) =>
      encode_browser_store_error(Unavailable(reason))
    @browser_core.BrowserStoreError::UnsupportedSchemaVersion(
      found~,
      max_supported~,
    ) =>
      encode_browser_store_error(
        UnsupportedSchemaVersion(found~, max_supported~),
      )
    @browser_core.BrowserStoreError::Closed(reason) =>
      encode_browser_store_error(Closed(reason))
    @browser_core.BrowserStoreError::StorageError(reason) =>
      encode_browser_store_error(StorageError(reason))
    @github.GitHubError::InvalidOwner(value) =>
      encode_github_error(InvalidOwner(value))
    @github.GitHubError::InvalidRepo(value) =>
      encode_github_error(InvalidRepo(value))
    @github.GitHubError::InvalidToken => encode_github_error(InvalidToken)
    @github.GitHubError::InvalidApiBase(value) =>
      encode_github_error(InvalidApiBase(value))
    @github.GitHubError::InvalidUserAgent(value) =>
      encode_github_error(InvalidUserAgent(value))
    @journal.GitError::InvalidBranch(value) =>
      encode_git_error(InvalidBranch(value))
    @journal.GitError::InvalidAttempts(count) =>
      encode_git_error(InvalidAttempts(count))
    @journal.GitError::CommandFailed(command, code) =>
      encode_git_error(CommandFailed(command, code))
    @journal.GitError::InvalidObject(kind) =>
      encode_git_error(InvalidObject(kind))
    @journal.GitError::LocalContention => encode_git_error(LocalContention)
    @journal.GitError::HistoryReplaced => encode_git_error(HistoryReplaced)
    @journal.JournalError::EmptyBatch => encode_journal_error(EmptyBatch)
    @journal.JournalError::LimitExceeded(kind) =>
      encode_journal_error(LimitExceeded(kind))
    @journal.JournalError::InvalidRecord(kind) =>
      encode_journal_error(InvalidRecord(kind))
    @journal.JournalError::IdentityConflict(id) =>
      encode_journal_error(IdentityConflict(id))
    @journal.JournalError::ChangedPrefix(stream) =>
      encode_journal_error(ChangedPrefix(stream))
    @journal.JournalError::Diverged => encode_journal_error(Diverged)
    @eventing.EventIdError::Empty(input~)
    | @eventing.StreamIdError::Empty(input~) =>
      encode_id_err(Some(input), None, None, None)
    @eventing.EventIdError::SurroundingWhitespace(input~)
    | @eventing.StreamIdError::SurroundingWhitespace(input~) =>
      encode_id_err(None, Some(input), None, None)
    @eventing.EventIdError::ControlCharacter(input~)
    | @eventing.StreamIdError::ControlCharacter(input~) =>
      encode_id_err(None, None, Some(input), None)
    @eventing.EventIdError::TooLong(input~, max_length~, actual_length~)
    | @eventing.StreamIdError::TooLong(input~, max_length~, actual_length~) =>
      encode_id_err(None, None, None, Some((input, max_length, actual_length)))
    @eventing.StreamVersionError::NonPositive(value~) =>
      @wire.tag_value(
        "nonPositive",
        @wire.obj([("value", @wire.encode_int64(value))]),
      )
    @wire.WireDecodeError::InvalidJson(reason~) =>
      @wire.encode_wire_decode_error(InvalidJson(reason~))
    @wire.WireDecodeError::ExpectedObject(context~) =>
      @wire.encode_wire_decode_error(ExpectedObject(context~))
    @wire.WireDecodeError::ExpectedString(field~) =>
      @wire.encode_wire_decode_error(ExpectedString(field~))
    @wire.WireDecodeError::ExpectedInt32(field~, reason~) =>
      @wire.encode_wire_decode_error(ExpectedInt32(field~, reason~))
    @wire.WireDecodeError::ExpectedInt64(field~, reason~) =>
      @wire.encode_wire_decode_error(ExpectedInt64(field~, reason~))
    @wire.WireDecodeError::ExpectedDouble(field~, reason~) =>
      @wire.encode_wire_decode_error(ExpectedDouble(field~, reason~))
    @wire.WireDecodeError::ExpectedBool(field~) =>
      @wire.encode_wire_decode_error(ExpectedBool(field~))
    @wire.WireDecodeError::ExpectedArray(field~) =>
      @wire.encode_wire_decode_error(ExpectedArray(field~))
    @wire.WireDecodeError::MissingField(field~) =>
      @wire.encode_wire_decode_error(MissingField(field~))
    @wire.WireDecodeError::InvalidVariant(context~, tag~) =>
      @wire.encode_wire_decode_error(InvalidVariant(context~, tag~))
    @wire.WireDecodeError::InvalidBlobIndex(index~, length~) =>
      @wire.encode_wire_decode_error(InvalidBlobIndex(index~, length~))
    @wire.WireDecodeError::InvalidDomainValue(field~, reason~) =>
      @wire.encode_wire_decode_error(InvalidDomainValue(field~, reason~))
    _ =>
      @wire.tag_value(
        "callbackError",
        @wire.obj([("reason", Json::string("unexpected git journal error"))]),
      )
  }
}

///|
/// Encode a `@journal.Prefix` into wire JSON.
pub fn encode_prefix(prefix : @journal.Prefix) -> Json {
  let version_json = match prefix.version {
    Some(v) => @wire.encode_int64(v.to_int64())
    None => Json::null()
  }
  @wire.obj([("version", version_json), ("digest", Json::string(prefix.digest))])
}

///|
/// Decode a `@journal.Prefix` from wire JSON.
pub fn decode_prefix(json : Json) -> @journal.Prefix raise {
  let map = @wire.expect_object(json, context="Prefix")
  let ver_json = @wire.require_field(map, "version")
  let version : @eventing.StreamVersion? = match ver_json {
    Null => None
    other => {
      let raw = @wire.expect_int64(other, field="version")
      Some(@eventing.StreamVersion(raw))
    }
  }
  let digest = @wire.expect_string(
    @wire.require_field(map, "digest"),
    field="digest",
  )
  @journal.Prefix(version~, digest~)
}

///|
/// Encode a `@journal.Event` into wire JSON using `blobs` for binary payload storage.
pub fn encode_event(event : @journal.Event, blobs : @wire.BlobTable) -> Json {
  let idx = blobs.push(@wire.clone_bytes(event.payload))
  @wire.obj([
    ("id", Json::string(event.id.as_string())),
    ("blobIndex", @wire.encode_int32(idx)),
  ])
}

///|
/// Decode a `@journal.Event` from wire JSON and `blobs`.
pub fn decode_event(
  json : Json,
  blobs : @wire.BlobTable,
) -> @journal.Event raise {
  let map = @wire.expect_object(json, context="JournalEvent")
  let id_str = @wire.expect_string(@wire.require_field(map, "id"), field="id")
  let id = @eventing.EventId(id_str)
  let blob_index = @wire.expect_int32(
    @wire.require_field(map, "blobIndex"),
    field="blobIndex",
  )
  let payload = @wire.clone_bytes(blobs.get(blob_index))
  @journal.Event(id, payload)
}

///|
/// Encode a `@journal.Batch` into wire JSON.
pub fn encode_batch(batch : @journal.Batch, blobs : @wire.BlobTable) -> Json {
  let events : Array[Json] = []
  for ev in batch.events {
    events.push(encode_event(ev, blobs))
  }
  @wire.obj([
    ("id", Json::string(batch.id.as_string())),
    ("stream", Json::string(batch.stream.as_string())),
    ("base", encode_prefix(batch.base)),
    ("events", Json::array(events)),
  ])
}

///|
/// Decode a `@journal.Batch` from wire JSON and `blobs`.
pub fn decode_batch(
  json : Json,
  blobs : @wire.BlobTable,
) -> @journal.Batch raise {
  let map = @wire.expect_object(json, context="Batch")
  let id = @journal.BatchId(
    @wire.expect_string(@wire.require_field(map, "id"), field="id"),
  )
  let stream = @eventing.StreamId(
    @wire.expect_string(@wire.require_field(map, "stream"), field="stream"),
  )
  let base = decode_prefix(@wire.require_field(map, "base"))
  let raw_events = @wire.expect_array(
    @wire.require_field(map, "events"),
    field="events",
  )
  let events : Array[@journal.Event] = []
  for item in raw_events {
    events.push(decode_event(item, blobs))
  }
  @journal.Batch(id, stream, base, events)
}

///|
/// Encode a `@journal.Entry` into wire JSON.
pub fn encode_entry(entry : @journal.Entry, blobs : @wire.BlobTable) -> Json {
  @wire.obj([
    ("batch", encode_batch(entry.batch, blobs)),
    ("tail", encode_prefix(entry.tail)),
  ])
}

///|
/// Encode a `@journal.Receipt` as an externally tagged camelCase JSON union.
pub fn encode_receipt(
  receipt : @journal.Receipt,
  blobs : @wire.BlobTable,
) -> Json {
  match receipt {
    Queued(batch) => @wire.tag_value("queued", encode_batch(batch, blobs))
    Published(entry) => @wire.tag_value("published", encode_entry(entry, blobs))
  }
}

///|
/// Encode a `@journal.Block` conflict reason.
pub fn encode_block(block : @journal.Block) -> Json {
  match block {
    Incompatible => @wire.tag_unit("incompatible")
    Capacity => @wire.tag_unit("capacity")
    Identity(id) =>
      @wire.tag_value("identity", @wire.obj([("id", Json::string(id))]))
    Dependency(batch_id) =>
      @wire.tag_value(
        "dependency",
        @wire.obj([("batchId", Json::string(batch_id.as_string()))]),
      )
  }
}

///|
/// Encode a `@journal.Conflict`.
pub fn encode_conflict(
  conflict : @journal.Conflict,
  blobs : @wire.BlobTable,
) -> Json {
  @wire.obj([
    ("proposal", encode_batch(conflict.proposal, blobs)),
    ("observed", encode_prefix(conflict.observed)),
    ("reason", encode_block(conflict.reason)),
  ])
}

///|
/// Encode a `@journal.Outcome`.
pub fn encode_outcome(
  outcome : @journal.Outcome,
  blobs : @wire.BlobTable,
) -> Json {
  match outcome {
    Confirmed => @wire.tag_unit("confirmed")
    Deferred => @wire.tag_unit("deferred")
    Conflicted(conflicts) => {
      let arr : Array[Json] = []
      for c in conflicts {
        arr.push(encode_conflict(c, blobs))
      }
      @wire.tag_value(
        "conflicted",
        @wire.obj([("conflicts", Json::array(arr))]),
      )
    }
  }
}

///|
/// Encode a `@journal.Push` result.
pub fn encode_push(push : @journal.Push) -> Json {
  match push {
    NoChange => @wire.tag_unit("noChange")
    Sent => @wire.tag_unit("sent")
    Unconfirmed => @wire.tag_unit("unconfirmed")
  }
}

///|
/// Encode a `@journal.Revision` including its commit ID, stream tails, ordered entries, and cursor.
pub fn encode_revision(
  revision : @journal.Revision,
  blobs : @wire.BlobTable,
) -> Json {
  let commit_json = match revision.commit_id() {
    Some(id) => Json::string(id)
    None => Json::null()
  }
  let streams_json : Array[Json] = []
  let entries_json : Array[Json] = []
  for stream in revision.history.streams() {
    streams_json.push(
      @wire.obj([
        ("stream", Json::string(stream.as_string())),
        ("tail", encode_prefix(revision.history.tail(stream))),
      ]),
    )
    for entry in revision.history.read(stream) {
      entries_json.push(encode_entry(entry, blobs))
    }
  }
  @wire.obj([
    ("commitId", commit_json),
    ("streams", Json::array(streams_json)),
    ("entries", Json::array(entries_json)),
    ("cursor", Json::string(revision.history.cursor().encode())),
  ])
}

///|
/// Encode a `@journal.SyncResult`.
pub fn encode_sync_result(
  result : @journal.SyncResult,
  blobs : @wire.BlobTable,
) -> Json {
  let pending_json : Array[Json] = []
  for batch in result.pending {
    pending_json.push(encode_batch(batch, blobs))
  }
  @wire.obj([
    ("revision", encode_revision(result.revision, blobs)),
    ("pending", Json::array(pending_json)),
    ("outcome", encode_outcome(result.outcome, blobs)),
  ])
}

///|
/// Decode a `@journal.Decision` from externally tagged camelCase wire JSON.
pub fn decode_replay_decision(
  json : Json,
) -> @journal.Decision raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(json, context="Decision")
  match tag {
    "acceptReplay" => {
      @wire.expect_unit_payload(payload, context="Decision.acceptReplay")
      AcceptReplay
    }
    "rejectReplay" => {
      @wire.expect_unit_payload(payload, context="Decision.rejectReplay")
      RejectReplay
    }
    _ => raise @wire.WireDecodeError::InvalidVariant(context="Decision", tag~)
  }
}

///|
/// Parse a `@journal.Branch` from a JSON string value.
pub fn decode_branch(json : Json) -> @journal.Branch raise {
  let text = @wire.expect_string(json, field="branch")
  @journal.Branch(text)
}

///|
/// Parse `@journal.Attempts` from a JSON integer value.
pub fn decode_attempts(json : Json) -> @journal.Attempts raise {
  let count = @wire.expect_int32(json, field="attempts")
  @journal.Attempts(count)
}

///|
/// Parse `@github.GitHubOwner` from a JSON string value.
pub fn decode_github_owner(json : Json) -> @github.GitHubOwner raise {
  let text = @wire.expect_string(json, field="owner")
  @github.GitHubOwner(text)
}

///|
/// Parse `@github.GitHubRepo` from a JSON string value.
pub fn decode_github_repo(json : Json) -> @github.GitHubRepo raise {
  let text = @wire.expect_string(json, field="repo")
  @github.GitHubRepo(text)
}

///|
/// Parse `@github.GitHubToken` from a JSON string value.
pub fn decode_github_token(json : Json) -> @github.GitHubToken raise {
  let text = @wire.expect_string(json, field="token")
  @github.GitHubToken(text)
}

///|
/// Parse `@github.GitHubApiBase` from a JSON string value.
pub fn decode_github_api_base(json : Json) -> @github.GitHubApiBase raise {
  let text = @wire.expect_string(json, field="apiBase")
  @github.GitHubApiBase(text)
}

///|
/// Parse `@github.GitHubConfig` from a JSON object (`{ owner, repo, token, apiBase?, userAgent? }`).
pub fn decode_github_config(json : Json) -> @github.GitHubConfig raise {
  let map = @wire.expect_object(json, context="GitHubConfig")
  let owner = decode_github_owner(@wire.require_field(map, "owner"))
  let repo = decode_github_repo(@wire.require_field(map, "repo"))
  let token = decode_github_token(@wire.require_field(map, "token"))
  let api_base = match map.get("apiBase") {
    None | Some(Null) => @github.GitHubApiBase::default()
    Some(other) => decode_github_api_base(other)
  }
  match map.get("userAgent") {
    None | Some(Null) => @github.GitHubConfig(owner~, repo~, token~, api_base~)
    Some(other) => {
      let user_agent = @wire.expect_string(other, field="userAgent")
      @github.GitHubConfig(owner~, repo~, token~, api_base~, user_agent~)
    }
  }
}

///|
/// Parse `@browser_core.BrowserDbName` from a JSON string value.
pub fn decode_browser_db_name(json : Json) -> @browser_core.BrowserDbName raise {
  let text = @wire.expect_string(json, field="database")
  @browser_core.BrowserDbName(text)
}

///|
/// Parse `@browser_core.BrowserChannelName` from a JSON string value.
pub fn decode_browser_channel_name(
  json : Json,
) -> @browser_core.BrowserChannelName raise {
  let text = @wire.expect_string(json, field="broadcastChannel")
  @browser_core.BrowserChannelName(text)
}

///|
/// Parse `@browser_core.BrowserJournalConfig` from `{ database, broadcastChannel?, github }`.
pub fn decode_browser_journal_config(
  json : Json,
) -> @browser_core.BrowserJournalConfig raise {
  let map = @wire.expect_object(json, context="BrowserJournalConfig")
  let database = decode_browser_db_name(@wire.require_field(map, "database"))
  let github = decode_github_config(@wire.require_field(map, "github"))
  match map.get("broadcastChannel") {
    None | Some(Null) => @browser_core.BrowserJournalConfig(database~, github~)
    Some(other) => {
      let broadcast_channel = decode_browser_channel_name(other)
      @browser_core.BrowserJournalConfig(database~, github~, broadcast_channel~)
    }
  }
}

///|
/// Encode `@browser_core.QueueNotification` into externally tagged camelCase wire JSON.
pub fn encode_queue_notification(
  notif : @browser_core.QueueNotification,
) -> Json {
  let published_json = match notif.published() {
    Some(oid) => Json::string(oid.as_string())
    None => Json::null()
  }
  @wire.obj([
    ("database", Json::string(notif.database().as_string())),
    ("branch", Json::string(notif.branch().as_string())),
    ("localRef", Json::string(notif.local_ref().as_string())),
    ("published", published_json),
    ("version", @wire.encode_int64(notif.version())),
  ])
}
