///|
let journal_kind : String = "git_journal"

///|
let remote_kind : String = "git_remote"

///|
let publication_kind : String = "git_publication"

///|

///|
priv suberror ReplayCallbackError {
  Failed(String)
}

///|
fn make_replay_trampoline(
  cb : JsReplayCallback,
  has_replay : Bool,
) -> (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision raise {
  if !has_replay {
    return (_, _) => RejectReplay
  }
  (batch, seen) => {
    let batch_blobs = @wire.BlobTable::new()
    let batch_json = @git_wire.encode_batch(batch, batch_blobs)
    let batch_reply = reply_of(
      @wire.WireReply::ok(batch_json, blobs=batch_blobs.to_readonly_array()),
    )
    let seen_blobs = @wire.BlobTable::new()
    let seen_arr : Array[Json] = []
    for entry in seen {
      seen_arr.push(@git_wire.encode_entry(entry, seen_blobs))
    }
    let seen_reply = reply_of(
      @wire.WireReply::ok(
        Json::array(seen_arr),
        blobs=seen_blobs.to_readonly_array(),
      ),
    )
    let res = js_invoke_replay(cb, batch_reply, seen_reply)
    if !res.ok() {
      raise ReplayCallbackError::Failed(res.error())
    }
    let parsed = @wire.parse_json(res.json()) catch {
      err => raise ReplayCallbackError::Failed(err.message())
    }
    @git_wire.decode_replay_decision(parsed) catch {
      err => raise ReplayCallbackError::Failed(err.message())
    }
  }
}

///|
/// Validate a `Branch` name string and return its canonical value.
#export_name("git_parse_branch")
pub fn git_parse_branch(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.Branch, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseBranch")
    let branch = @git_wire.decode_branch(@wire.require_field(map, "value"))
    Ok(branch)
  } catch {
    err => Err(err)
  }
  match result {
    Ok(branch) =>
      reply_of(@wire.WireReply::ok(Json::string(branch.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate an `Attempts` integer count (`1..=16`).
#export_name("git_parse_attempts")
pub fn git_parse_attempts(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.Attempts, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseAttempts")
    let attempts = @git_wire.decode_attempts(@wire.require_field(map, "count"))
    Ok(attempts)
  } catch {
    err => Err(err)
  }
  match result {
    Ok(attempts) =>
      reply_of(@wire.WireReply::ok(@wire.encode_int32(attempts.as_int32())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `BatchId` string.
#export_name("git_parse_batch_id")
pub fn git_parse_batch_id(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.BatchId, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseBatchId")
    let raw = @wire.expect_string(
      @wire.require_field(map, "value"),
      field="value",
    )
    Ok(@journal.BatchId(raw))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(id) => reply_of(@wire.WireReply::ok(Json::string(id.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `Batch` (including event count and payload size bounds) and return its normalized wire shape.
#export_name("git_parse_batch")
pub fn git_parse_batch(json_str : String, raw_blobs : JsBlobs) -> JsBridgeReply {
  let result : Result[@journal.Batch, Error] = try {
    let blobs = decode_js_blobs(raw_blobs)
    let parsed = @wire.parse_json(json_str)
    Ok(@git_wire.decode_batch(parsed, blobs))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(batch) => {
      let out_blobs = @wire.BlobTable::new()
      let encoded = @git_wire.encode_batch(batch, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    }
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate and normalize an encoded journal `Cursor` string.
#export_name("git_parse_cursor")
pub fn git_parse_cursor(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.Cursor, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseCursor")
    let raw = @wire.expect_string(
      @wire.require_field(map, "encoded"),
      field="encoded",
    )
    Ok(@journal.Cursor::decode(raw))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(cursor) => reply_of(@wire.WireReply::ok(Json::string(cursor.encode())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Return the canonical empty stream `Prefix`.
#export_name("git_prefix_empty")
pub fn git_prefix_empty() -> JsBridgeReply {
  reply_of(
    @wire.WireReply::ok(@git_wire.encode_prefix(@journal.Prefix::empty())),
  )
}

///|
/// Return the canonical empty journal `Cursor` string.
#export_name("git_cursor_start")
pub fn git_cursor_start() -> JsBridgeReply {
  reply_of(@wire.WireReply::ok(Json::string(@journal.Cursor::start().encode())))
}

///|
/// Create a fresh shared `InMemoryGitRemote` handle for in-memory testing.
#export_name("git_remote_in_memory")
pub fn git_remote_in_memory() -> JsBridgeReply {
  let remote = @eventing_git.InMemoryGitRemote()
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(remote_kind, remote),
  )
}

///|
/// Open a CLI-backed `Journal` on a local Git repository directory and validated `Branch`.
#export_name("git_journal_open")
pub fn git_journal_open(json_str : String) -> JsBridgeReply {
  let result : Result[@eventing_git.Journal, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="openJournal")
    let directory = @wire.expect_string(
      @wire.require_field(map, "directory"),
      field="directory",
    )
    guard !directory.trim().is_empty() else {
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="directory",
        reason="directory cannot be empty",
      )
    }
    let branch = @git_wire.decode_branch(@wire.require_field(map, "branch"))
    Ok(@eventing_git.Journal(directory, branch))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(journal) =>
      reply_with_handle(
        @wire.WireReply::ok_unit(),
        wrap_handle(journal_kind, journal),
      )
    Err(err) => any_err_reply(err)
  }
}

///|
/// Open an in-memory `Journal` connected to a shared `InMemoryGitRemote` handle.
#export_name("git_journal_in_memory")
pub fn git_journal_in_memory(
  remote_handle : JsHandle,
  json_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(remote_handle, remote_kind) is Some(remote) else {
    return invalid_handle_reply(remote_kind)
  }
  let r : @eventing_git.InMemoryGitRemote = remote
  let result : Result[@eventing_git.Journal, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="inMemoryJournal")
    let branch = @git_wire.decode_branch(@wire.require_field(map, "branch"))
    let backend = @eventing_git.InMemoryGitBackend::connect(r)
    Ok(@eventing_git.Journal::with_backend(branch, backend))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(journal) =>
      reply_with_handle(
        @wire.WireReply::ok_unit(),
        wrap_handle(journal_kind, journal),
      )
    Err(err) => any_err_reply(err)
  }
}

///|
/// Append a batch offline to a `Journal`.
#export_name("git_journal_append")
pub fn git_journal_append(
  handle : JsHandle,
  json_str : String,
  raw_blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    try {
      let blobs = decode_js_blobs(raw_blobs)
      let parsed = @wire.parse_json(json_str)
      let batch = @git_wire.decode_batch(parsed, blobs)
      let receipt = journal.append(batch)
      let out_blobs = @wire.BlobTable::new()
      let encoded = @git_wire.encode_receipt(receipt, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Read the last verified published `Revision` without network I/O.
#export_name("git_journal_published")
pub fn git_journal_published(
  handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    try {
      let rev = journal.published()
      let out_blobs = @wire.BlobTable::new()
      let encoded = @git_wire.encode_revision(rev, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Read all currently pending local batches.
#export_name("git_journal_pending")
pub fn git_journal_pending(
  handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    try {
      let pending = journal.pending()
      let out_blobs = @wire.BlobTable::new()
      let arr : Array[Json] = []
      for batch in pending {
        arr.push(@git_wire.encode_batch(batch, out_blobs))
      }
      reply_of(
        @wire.WireReply::ok(
          Json::array(arr),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Preview a stream including local pending batches.
#export_name("git_journal_preview")
pub fn git_journal_preview(
  handle : JsHandle,
  json_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    try {
      let parsed = @wire.parse_json(json_str)
      let map = @wire.expect_object(parsed, context="preview")
      let stream = @eventing.StreamId(
        @wire.expect_string(@wire.require_field(map, "stream"), field="stream"),
      )
      let entries = journal.preview(stream)
      let out_blobs = @wire.BlobTable::new()
      let arr : Array[Json] = []
      for entry in entries {
        arr.push(@git_wire.encode_entry(entry, out_blobs))
      }
      reply_of(
        @wire.WireReply::ok(
          Json::array(arr),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Scan the current verified `published()` revision starting after an optional encoded `Cursor`.
#export_name("git_journal_scan")
pub fn git_journal_scan(
  handle : JsHandle,
  json_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    try {
      let parsed = @wire.parse_json(json_str)
      let map = @wire.expect_object(parsed, context="scan")
      let after : @journal.Cursor = match map.get("after") {
        None | Some(Null) => @journal.Cursor::start()
        Some(other) =>
          @journal.Cursor::decode(@wire.expect_string(other, field="after"))
      }
      let rev = journal.published()
      let (entries, next_cursor) = rev.scan(after~)
      let out_blobs = @wire.BlobTable::new()
      let arr : Array[Json] = []
      for entry in entries {
        arr.push(@git_wire.encode_entry(entry, out_blobs))
      }
      let body = @wire.obj([
        ("entries", Json::array(arr)),
        ("cursor", Json::string(next_cursor.encode())),
      ])
      reply_of(@wire.WireReply::ok(body, blobs=out_blobs.to_readonly_array()))
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Prepare a single publication candidate, returning a `Publication` handle and planned additions/conflicts.
#export_name("git_journal_prepare")
pub fn git_journal_prepare(
  handle : JsHandle,
  replay : JsReplayCallback,
  has_replay : Bool,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    let replay_fn = make_replay_trampoline(replay, has_replay)
    try {
      let pub_val = journal.prepare(replay=replay_fn)
      let out_blobs = @wire.BlobTable::new()
      let additions : Array[Json] = []
      for batch in pub_val.plan.additions {
        additions.push(@git_wire.encode_batch(batch, out_blobs))
      }
      let conflicts : Array[Json] = []
      for conflict in pub_val.plan.conflicts {
        conflicts.push(@git_wire.encode_conflict(conflict, out_blobs))
      }
      let body = @wire.obj([
        ("additions", Json::array(additions)),
        ("conflicts", Json::array(conflicts)),
      ])
      reply_with_handle(
        @wire.WireReply::ok(body, blobs=out_blobs.to_readonly_array()),
        wrap_handle(publication_kind, pub_val),
      )
    } catch {
      ReplayCallbackError::Failed(reason) => callback_error_reply(reason)
      err => any_err_reply(err)
    }
  })
}

///|
/// Push a previously prepared `Publication` handle once.
#export_name("git_publication_push")
pub fn git_publication_push(
  pub_handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(pub_handle, publication_kind) is Some(p) else {
      return invalid_handle_reply(publication_kind)
    }
    let publication : @eventing_git.Publication = p
    try {
      let res = publication.push()
      reply_of(@wire.WireReply::ok(@git_wire.encode_push(res)))
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
/// Reconcile and publish pending proposals to the remote branch.
#export_name("git_journal_sync")
pub fn git_journal_sync(
  handle : JsHandle,
  json_str : String,
  replay : JsReplayCallback,
  has_replay : Bool,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @eventing_git.Journal = j
    let replay_fn = make_replay_trampoline(replay, has_replay)
    try {
      let parsed = @wire.parse_json(json_str)
      let map = @wire.expect_object(parsed, context="sync")
      let attempts : @journal.Attempts = match map.get("attempts") {
        None | Some(Null) => @journal.Attempts::default()
        Some(other) => @git_wire.decode_attempts(other)
      }
      let result = journal.sync(replay=replay_fn, attempts~)
      let out_blobs = @wire.BlobTable::new()
      let encoded = @git_wire.encode_sync_result(result, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    } catch {
      ReplayCallbackError::Failed(reason) => callback_error_reply(reason)
      err => any_err_reply(err)
    }
  })
}

///|
/// Validate a `GitHubOwner` string.
#export_name("git_parse_github_owner")
pub fn git_parse_github_owner(json_str : String) -> JsBridgeReply {
  let result : Result[@github.GitHubOwner, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseGitHubOwner")
    Ok(@git_wire.decode_github_owner(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(v) => reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `GitHubRepo` string.
#export_name("git_parse_github_repo")
pub fn git_parse_github_repo(json_str : String) -> JsBridgeReply {
  let result : Result[@github.GitHubRepo, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseGitHubRepo")
    Ok(@git_wire.decode_github_repo(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(v) => reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `GitHubToken` string without echoing the secret back.
#export_name("git_parse_github_token")
pub fn git_parse_github_token(json_str : String) -> JsBridgeReply {
  let result : Result[@github.GitHubToken, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseGitHubToken")
    Ok(@git_wire.decode_github_token(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(_) => reply_of(@wire.WireReply::ok_unit())
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `GitHubApiBase` URL string.
#export_name("git_parse_github_api_base")
pub fn git_parse_github_api_base(json_str : String) -> JsBridgeReply {
  let result : Result[@github.GitHubApiBase, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseGitHubApiBase")
    Ok(@git_wire.decode_github_api_base(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(v) => reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Validate a `QueueDir` path string for durable zero-CLI `FileQueueStore` persistence.
#export_name("git_parse_queue_dir")
pub fn git_parse_queue_dir(json_str : String) -> JsBridgeReply {
  let result : Result[@eventing_git.QueueDir, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseQueueDir")
    let raw = @wire.expect_string(
      @wire.require_field(map, "value"),
      field="value",
    )
    Ok(@eventing_git.QueueDir(raw))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(dir) => reply_of(@wire.WireReply::ok(Json::string(dir.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
/// Open a zero-CLI GitHub REST `Journal` using `AsyncHttpTransport` and optional durable `FileQueueStore`.
#export_name("git_journal_github")
pub fn git_journal_github(json_str : String) -> JsBridgeReply {
  let result : Result[@eventing_git.Journal, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="githubJournal")
    let branch = @git_wire.decode_branch(@wire.require_field(map, "branch"))
    let config = @git_wire.decode_github_config(
      @wire.require_field(map, "github"),
    )
    let queue_dir : @eventing_git.QueueDir? = match map.get("queueDir") {
      None | Some(Null) => None
      Some(other) =>
        Some(
          @eventing_git.QueueDir(@wire.expect_string(other, field="queueDir")),
        )
    }
    Ok(@eventing_git.Journal::github(branch~, config~, queue_dir?))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(journal) =>
      reply_with_handle(
        @wire.WireReply::ok_unit(),
        wrap_handle(journal_kind, journal),
      )
    Err(err) => any_err_reply(err)
  }
}
