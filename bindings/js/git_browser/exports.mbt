///|
let env_kind : String = "browser_idb_env"

///|
let journal_kind : String = "browser_git_journal"

///|
let publication_kind : String = "browser_git_publication"

///|
let unsub_kind : String = "browser_git_unsub"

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
#export_name("gb_parse_db_name")
pub fn gb_parse_db_name(json_str : String) -> JsBridgeReply {
  let result : Result[@browser_core.BrowserDbName, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseBrowserDbName")
    Ok(@git_wire.decode_browser_db_name(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(v) => reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
#export_name("gb_parse_channel_name")
pub fn gb_parse_channel_name(json_str : String) -> JsBridgeReply {
  let result : Result[@browser_core.BrowserChannelName, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseBrowserChannelName")
    Ok(@git_wire.decode_browser_channel_name(@wire.require_field(map, "value")))
  } catch {
    err => Err(err)
  }
  match result {
    Ok(v) => reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    Err(err) => any_err_reply(err)
  }
}

///|
#export_name("gb_parse_owner")
pub fn gb_parse_owner(json_str : String) -> JsBridgeReply {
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
#export_name("gb_parse_repo")
pub fn gb_parse_repo(json_str : String) -> JsBridgeReply {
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
#export_name("gb_parse_token")
pub fn gb_parse_token(json_str : String) -> JsBridgeReply {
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
#export_name("gb_parse_api_base")
pub fn gb_parse_api_base(json_str : String) -> JsBridgeReply {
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
#export_name("gb_parse_branch")
pub fn gb_parse_branch(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.Branch, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseBranch")
    Ok(@git_wire.decode_branch(@wire.require_field(map, "value")))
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
#export_name("gb_parse_attempts")
pub fn gb_parse_attempts(json_str : String) -> JsBridgeReply {
  let result : Result[@journal.Attempts, Error] = try {
    let parsed = @wire.parse_json(json_str)
    let map = @wire.expect_object(parsed, context="parseAttempts")
    Ok(@git_wire.decode_attempts(@wire.require_field(map, "count")))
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
#export_name("gb_parse_batch_id")
pub fn gb_parse_batch_id(json_str : String) -> JsBridgeReply {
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
#export_name("gb_parse_batch")
pub fn gb_parse_batch(json_str : String, raw_blobs : JsBlobs) -> JsBridgeReply {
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
#export_name("gb_parse_cursor")
pub fn gb_parse_cursor(json_str : String) -> JsBridgeReply {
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
#export_name("gb_prefix_empty")
pub fn gb_prefix_empty() -> JsBridgeReply {
  reply_of(
    @wire.WireReply::ok(@git_wire.encode_prefix(@journal.Prefix::empty())),
  )
}

///|
#export_name("gb_cursor_start")
pub fn gb_cursor_start() -> JsBridgeReply {
  reply_of(@wire.WireReply::ok(Json::string(@journal.Cursor::start().encode())))
}

///|
#export_name("gb_env_global")
pub fn gb_env_global() -> JsBridgeReply {
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(env_kind, @browser.BrowserIdbEnv::global()),
  )
}

///|
#export_name("gb_env_unavailable")
pub fn gb_env_unavailable() -> JsBridgeReply {
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(env_kind, @browser.BrowserIdbEnv::unavailable()),
  )
}

///|
#export_name("gb_env_custom")
pub fn gb_env_custom(raw_env : JsRawEnv) -> JsBridgeReply {
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(env_kind, js_normalize_env(raw_env)),
  )
}

///|
/// Open a browser IndexedDB + GitHub REST journal.
#export_name("gb_journal_open")
pub fn gb_journal_open(
  json_str : String,
  env_handle : JsHandle,
  has_env : Bool,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    let env : @browser.BrowserIdbEnv = if has_env {
      guard unwrap_handle(env_handle, env_kind) is Some(e) else {
        return invalid_handle_reply(env_kind)
      }
      e
    } else {
      @browser.BrowserIdbEnv::global()
    }
    try {
      let parsed = @wire.parse_json(json_str)
      let map = @wire.expect_object(parsed, context="openBrowserGitJournal")
      let branch = @git_wire.decode_branch(@wire.require_field(map, "branch"))
      let config = @git_wire.decode_browser_journal_config(parsed)
      let journal = @browser.BrowserGitJournal::open(branch~, config~, env~)
      reply_with_handle(
        @wire.WireReply::ok_unit(),
        wrap_handle(journal_kind, journal),
      )
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
#export_name("gb_journal_append")
pub fn gb_journal_append(
  handle : JsHandle,
  json_str : String,
  raw_blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_published")
pub fn gb_journal_published(
  handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_pending")
pub fn gb_journal_pending(
  handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_preview")
pub fn gb_journal_preview(
  handle : JsHandle,
  json_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_scan")
pub fn gb_journal_scan(
  handle : JsHandle,
  json_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_prepare")
pub fn gb_journal_prepare(
  handle : JsHandle,
  replay : JsReplayCallback,
  has_replay : Bool,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_publication_push")
pub fn gb_publication_push(
  pub_handle : JsHandle,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(pub_handle, publication_kind) is Some(p) else {
      return invalid_handle_reply(publication_kind)
    }
    let publication : @journal.Publication = p
    try {
      let res = publication.push()
      reply_of(@wire.WireReply::ok(@git_wire.encode_push(res)))
    } catch {
      err => any_err_reply(err)
    }
  })
}

///|
#export_name("gb_journal_sync")
pub fn gb_journal_sync(
  handle : JsHandle,
  json_str : String,
  replay : JsReplayCallback,
  has_replay : Bool,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(() => {
    guard unwrap_handle(handle, journal_kind) is Some(j) else {
      return invalid_handle_reply(journal_kind)
    }
    let journal : @browser.BrowserGitJournal = j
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
#export_name("gb_journal_subscribe")
pub fn gb_journal_subscribe(
  handle : JsHandle,
  cb : JsSubscribeCallback,
) -> JsBridgeReply {
  guard unwrap_handle(handle, journal_kind) is Some(j) else {
    return invalid_handle_reply(journal_kind)
  }
  guard js_is_function_sub(cb) else {
    return callback_error_reply("subscribe callback must be a function")
  }
  let journal : @browser.BrowserGitJournal = j
  let unsub = journal.subscribe(notif => {
    let encoded = @git_wire.encode_queue_notification(notif)
    js_invoke_subscribe(cb, reply_of(@wire.WireReply::ok(encoded)))
  })
  reply_with_handle(@wire.WireReply::ok_unit(), wrap_handle(unsub_kind, unsub))
}

///|
#export_name("gb_unsubscribe")
pub fn gb_unsubscribe(unsub_handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(unsub_handle, unsub_kind) is Some(fn_val) else {
    return invalid_handle_reply(unsub_kind)
  }
  let unsub : () -> Unit = fn_val
  unsub()
  reply_of(@wire.WireReply::ok_unit())
}

///|
#export_name("gb_journal_close")
pub fn gb_journal_close(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, journal_kind) is Some(j) else {
    return invalid_handle_reply(journal_kind)
  }
  let journal : @browser.BrowserGitJournal = j
  journal.close()
  reply_of(@wire.WireReply::ok_unit())
}

///|
#export_name("gb_journal_is_closed")
pub fn gb_journal_is_closed(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, journal_kind) is Some(j) else {
    return invalid_handle_reply(journal_kind)
  }
  let journal : @browser.BrowserGitJournal = j
  reply_of(@wire.WireReply::ok(Json::boolean(journal.is_closed())))
}
