///|
/// Failure raised by `PgNotificationListener` during dedicated-connection `LISTEN` handshake,
/// notification polling, or typed payload decoding.
#derive(Eq, Debug)
pub(all) suberror PgListenerError {
  /// Failed to open, subscribe, or read from the dedicated PostgreSQL listener connection.
  ConnectionError(reason~ : String)
  /// PostgreSQL returned an `ErrorResponse` frame on the dedicated listener connection.
  ServerError(sqlstate~ : @sql.SqlState?, reason~ : String)
  /// Wire framing error or mid-frame interruption on the dedicated listener connection.
  ProtocolError(reason~ : String)
  /// A notification on the subscribed channel did not match the typed `EventNotification` JSON schema.
  InvalidPayload(
    channel~ : @sql.PgChannelName,
    payload~ : String,
    error~ : @sql.EventNotificationError,
  )
  /// Another task is already awaiting `next_notification` on this dedicated listener.
  ConcurrentWait
}

///|
/// Outcome of awaiting one notification on a dedicated `PgNotificationListener`.
#derive(Eq, Debug)
pub(all) enum NotificationPollResult {
  /// A typed transactional event notification arrived on the subscribed channel.
  Received(@sql.EventNotification)
  /// The configured finite timeout elapsed with no notification; the dedicated connection stays
  /// open and synchronized on a frame boundary for subsequent waits.
  TimedOut
  /// The listener was closed before or during the wait; the dedicated connection is released.
  Closed
}

///|
priv enum RawPollOutcome {
  Notification(String)
  TimedOut
  Closed
  ServerError(@sql.SqlState?, String)
  ProtocolError(String)
  ConnectionError(String)
}

///|
/// Dedicated-connection PostgreSQL `LISTEN`/`NOTIFY` listener.
///
/// Owns a private standalone `@moonpostgres.PgConn` that is never borrowed from `PgPool` /
/// `moondb/apool` and never executes regular queries after the initial `LISTEN` handshake,
/// guaranteeing zero dropped `'A'` (`NotificationResponse`) frames during concurrent query-pool
/// traffic.
///
/// Supports finite timeouts (returning `NotificationPollResult::TimedOut` while keeping the
/// connection usable), explicit concurrent `close()` (unblocking active waits with
/// `NotificationPollResult::Closed`), and cancel-safe `defer` cleanup that closes the dedicated
/// connection immediately on task cancellation so half-read wire frames can never corrupt the
/// stream.
pub struct PgNotificationListener {
  priv conn : @moonpostgres.PgConn?
  priv wire : @moonpostgres.PgWire
  priv channel : @sql.PgChannelName
  priv backend_pid : Int32
  priv mut closed : Bool
  priv mut transport_closed : Bool
  priv mut waiting : Bool
  priv close_cond : @cond_var.Cond
  priv wait_done_cond : @cond_var.Cond
}

///|
fn PgNotificationListener::from_conn(
  conn : @moonpostgres.PgConn,
  channel : @sql.PgChannelName,
) -> PgNotificationListener {
  PgNotificationListener::{
    conn: Some(conn),
    wire: conn.stream,
    channel,
    backend_pid: conn.backend_pid(),
    closed: false,
    transport_closed: false,
    waiting: false,
    close_cond: @cond_var.Cond(),
    wait_done_cond: @cond_var.Cond(),
  }
}

///|
fn PgNotificationListener::is_conn_closed(
  self : PgNotificationListener,
) -> Bool {
  if self.transport_closed {
    true
  } else {
    match self.conn {
      Some(c) => c.is_closed()
      None => false
    }
  }
}

///|
async fn PgNotificationListener::close_transport(
  self : PgNotificationListener,
  raw_only~ : Bool,
) -> Unit nocancel {
  if self.transport_closed {
    return
  }
  self.transport_closed = true
  @async.protect_from_cancel(() => {
    if raw_only {
      self.wire.close()
    } else {
      match self.conn {
        Some(c) => c.close()
        None => self.wire.close()
      }
    }
  }) catch {
    _ => ()
  }
}

///|
/// Open a dedicated standalone PostgreSQL connection from `connection`, issue `LISTEN` on
/// `channel` once during handshake, and return a `PgNotificationListener`.
///
/// Never checks out a connection from `PgPool` or `moondb/apool`. If the `LISTEN` handshake fails
/// or the task is cancelled mid-handshake, the standalone connection is closed before unwinding.
pub async fn PgNotificationListener::connect(
  connection~ : @sql.PgConnectionConfig,
  channel~ : @sql.PgChannelName,
) -> PgNotificationListener raise PgListenerError {
  let driver = @moonpostgres.PgDriver::new(
    host=connection.host(),
    port=connection.port(),
    user=connection.user(),
    password=connection.password(),
    database=connection.database(),
  )
  let conn = driver.connect() catch {
    err => raise db_error_to_listener_error(err)
  }
  let mut ready = false
  defer (if !ready {
    @async.protect_from_cancel(() => conn.close()) catch {
      _ => ()
    }
  })
  conn.listen(channel.as_string()) catch {
    err => raise db_error_to_listener_error(err)
  }
  ready = true
  PgNotificationListener::from_conn(conn, channel)
}

///|
/// Return the validated `@sql.PgChannelName` this listener is subscribed to.
pub fn PgNotificationListener::channel(
  self : PgNotificationListener,
) -> @sql.PgChannelName {
  self.channel
}

///|
/// Return whether this listener has been closed or disconnected.
pub fn PgNotificationListener::is_closed(self : PgNotificationListener) -> Bool {
  self.closed || self.is_conn_closed()
}

///|
/// Return the PostgreSQL server backend process ID of this dedicated listener session.
pub fn PgNotificationListener::backend_pid(
  self : PgNotificationListener,
) -> Int32 {
  self.backend_pid
}

///|
/// Close this listener idempotently, promptly unblocking any active `next_notification` wait with
/// `NotificationPollResult::Closed` and releasing the dedicated PostgreSQL connection.
///
/// Protected against task cancellation so `defer listener.close()` always cleans up sockets.
pub async fn PgNotificationListener::close(
  self : PgNotificationListener,
) -> Unit noraise {
  @async.protect_from_cancel(() => {
    self.closed = true
    self.close_cond.broadcast()
    while self.waiting {
      self.wait_done_cond.wait()
    }
    self.close_transport(raw_only=false)
  }) catch {
    _ => ()
  }
}

///|
fn db_error_to_listener_error(err : @moondb.DbError) -> PgListenerError {
  match err {
    @moondb.DbError::Server(detail) =>
      PgListenerError::ServerError(
        sqlstate=@sql.SqlState::parse_optional(detail.sqlstate),
        reason=detail.message,
      )
    @moondb.DbError::ConnectError(msg) =>
      PgListenerError::ConnectionError(reason=msg)
    @moondb.DbError::QueryError(msg) =>
      PgListenerError::ProtocolError(reason=msg)
    @moondb.DbError::TypeError(msg) =>
      PgListenerError::ProtocolError(reason=msg)
    @moondb.DbError::Closed =>
      PgListenerError::ConnectionError(
        reason="PostgreSQL listener connection is closed",
      )
  }
}

///|
/// Decode a big-endian signed 32-bit integer from 4 bytes.
fn read_be_i32(bytes : Bytes, offset : Int32) -> Int32 {
  let b0 = bytes[offset].to_int()
  let b1 = bytes[offset + 1].to_int()
  let b2 = bytes[offset + 2].to_int()
  let b3 = bytes[offset + 3].to_int()
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

///|
/// Read a NUL-terminated UTF-8 C-string from `payload` starting at `start`, returning
/// `(decoded_string, next_offset)` or `None` if unterminated.
fn read_cstring_at(payload : Bytes, start : Int32) -> (String, Int32)? {
  for i = start; i < payload.length(); i = i + 1 {
    if payload[i] == b'\x00' {
      let decoded = @moonpostgres.utf8_decode(payload[start:i].to_owned())
      return Some((decoded, i + 1))
    }
  }
  None
}

///|
/// Parse a PostgreSQL `'A'` (`NotificationResponse`) body: `Int32 backend_pid`, C-string channel,
/// C-string payload.
fn parse_notification_body(payload : Bytes) -> (String, String)? {
  if payload.length() < 6 {
    return None
  }
  // Skip 4-byte backend PID.
  guard read_cstring_at(payload, 4) is Some((channel, after_channel)) else {
    return None
  }
  guard read_cstring_at(payload, after_channel) is Some((body, _)) else {
    return None
  }
  Some((channel, body))
}

///|
/// Parse a PostgreSQL `'E'` (`ErrorResponse`) body for structured SQLSTATE (`'C'`) and message
/// (`'M'`) fields.
fn parse_error_response_body(payload : Bytes) -> (@sql.SqlState?, String) {
  let mut idx = 0
  let mut raw_sqlstate : String? = None
  let mut message = ""
  while idx < payload.length() {
    let field_type = payload[idx].to_int()
    idx += 1
    if field_type == 0 {
      break
    }
    guard read_cstring_at(payload, idx) is Some((text, next_idx)) else { break }
    idx = next_idx
    if field_type == 67 {
      // 'C' = SQLSTATE
      raw_sqlstate = Some(text)
    } else if field_type == 77 {
      // 'M' = message
      message = text
    }
  }
  (@sql.SqlState::parse_optional(raw_sqlstate), message)
}

///|
/// Sleep for `duration` milliseconds safely even when `duration.millis() > Int32::MAX`.
async fn sleep_duration_millis(duration : @sql.DurationMillis) -> Unit noraise {
  let max_chunk_ms : Int64 = 1_000_000_000L
  let mut remaining = duration.millis()
  while remaining > 0L {
    let chunk = if remaining > max_chunk_ms {
      max_chunk_ms.to_int()
    } else {
      remaining.to_int()
    }
    @async.sleep(chunk)
    remaining -= chunk.to_int64()
  }
}

///|
/// Await the next typed `EventNotification` on the subscribed channel, optionally bounded by a
/// finite `timeout`.
///
/// - Returns `NotificationPollResult::Received(notification)` when a matching `'A'` frame arrives
///   and decodes into a valid `EventNotification`.
/// - Returns `NotificationPollResult::TimedOut` when `timeout` expires while waiting on a frame
///   boundary, leaving the dedicated connection open and usable for subsequent waits.
/// - Returns `NotificationPollResult::Closed` if `close()` was called before or during the wait.
/// - On external task cancellation (or a mid-frame interruption), a cancel-safe `defer` closes
///   the dedicated `PgConn` immediately so half-read wire frames can never corrupt subsequent
///   reads and no socket is leaked.
pub async fn PgNotificationListener::next_notification(
  self : PgNotificationListener,
  timeout~ : @sql.DurationMillis? = None,
) -> NotificationPollResult raise PgListenerError {
  if self.closed || self.is_conn_closed() {
    self.closed = true
    return NotificationPollResult::Closed
  }
  if self.waiting {
    raise PgListenerError::ConcurrentWait
  }
  self.waiting = true
  let mut completed_normally = false
  let mut in_frame = false
  let mut must_close_conn = false
  defer {
    self.waiting = false
    if !completed_normally || in_frame || must_close_conn {
      self.closed = true
      self.close_cond.broadcast()
      // Close the transport directly without sending Terminate over a half-read frame when
      // interrupted mid-frame; otherwise send clean Terminate + close.
      @async.protect_from_cancel(() => self.close_transport(raw_only=in_frame)) catch {
        _ => ()
      }
    }
    self.wait_done_cond.broadcast()
  }
  let target_channel = self.channel.as_string()
  let outcome : RawPollOutcome = @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      while !self.closed {
        self.close_cond.wait()
      }
      group.return_immediately(RawPollOutcome::Closed)
    })
    match timeout {
      Some(dur) =>
        group.spawn_bg(no_wait=true, () => {
          sleep_duration_millis(dur)
          group.return_immediately(RawPollOutcome::TimedOut)
        })
      None => ()
    }
    for ;; {
      // Wait for byte 0 (message tag) before marking `in_frame = true`, so cancelling on an
      // idle timeout consumes zero bytes and leaves the wire strictly frame-aligned.
      let tag_bytes = self.wire.read_exactly(1) catch {
        err =>
          if self.closed || self.is_conn_closed() {
            return RawPollOutcome::Closed
          } else {
            return RawPollOutcome::ConnectionError(
              "read message tag failed: \{err}",
            )
          }
      }
      if tag_bytes.length() < 1 {
        return if self.closed || self.is_conn_closed() {
          RawPollOutcome::Closed
        } else {
          RawPollOutcome::ConnectionError(
            "connection closed before message tag",
          )
        }
      }
      in_frame = true
      let len_bytes = self.wire.read_exactly(4) catch {
        err =>
          if self.closed || self.is_conn_closed() {
            return RawPollOutcome::Closed
          } else {
            return RawPollOutcome::ConnectionError(
              "read message length failed: \{err}",
            )
          }
      }
      if len_bytes.length() < 4 {
        return RawPollOutcome::ProtocolError(
          "truncated PostgreSQL message length header",
        )
      }
      let frame_len = read_be_i32(len_bytes, 0)
      // Validate before subtracting 4 so negative 32-bit lengths (including Int32::MIN) cannot
      // wrap around into a huge positive allocation; cap well above PostgreSQL's 8000-byte NOTIFY
      // limit to protect against corrupted length headers.
      let max_listener_frame_bytes : Int32 = 1_048_576
      if frame_len < 4 || frame_len > max_listener_frame_bytes {
        return RawPollOutcome::ProtocolError(
          "invalid PostgreSQL message frame length: \{frame_len}",
        )
      }
      let body_len = frame_len - 4
      let body = if body_len == 0 {
        b""
      } else {
        self.wire.read_exactly(body_len) catch {
          err =>
            if self.closed || self.is_conn_closed() {
              return RawPollOutcome::Closed
            } else {
              return RawPollOutcome::ConnectionError(
                "read message body failed: \{err}",
              )
            }
        }
      }
      in_frame = false
      let tag = tag_bytes[0].to_int()
      match tag {
        // 'A' NotificationResponse
        65 =>
          match parse_notification_body(body) {
            Some((ch, payload)) =>
              if ch == target_channel {
                return RawPollOutcome::Notification(payload)
              }
            None =>
              return RawPollOutcome::ProtocolError(
                "malformed PostgreSQL NotificationResponse frame",
              )
          }
        // 'E' ErrorResponse
        69 => {
          let (sqlstate, msg) = parse_error_response_body(body)
          return RawPollOutcome::ServerError(sqlstate, msg)
        }
        // Ignore ParameterStatus ('S'), NoticeResponse ('N'), ReadyForQuery ('Z'), etc.
        _ => ()
      }
    }
  }) catch {
    err =>
      if self.closed || self.is_conn_closed() {
        RawPollOutcome::Closed
      } else {
        RawPollOutcome::ConnectionError("listener wait failed: \{err}")
      }
  }
  completed_normally = true
  match outcome {
    RawPollOutcome::Closed => NotificationPollResult::Closed
    RawPollOutcome::TimedOut =>
      if self.closed {
        NotificationPollResult::Closed
      } else if in_frame {
        // Timeout interrupted the reader mid-frame; `defer` closes the raw transport so
        // half-read wire frames can never leak into a later call.
        must_close_conn = true
        raise PgListenerError::ProtocolError(
          reason="wait interrupted mid-frame on PostgreSQL notification stream; connection closed",
        )
      } else {
        NotificationPollResult::TimedOut
      }
    RawPollOutcome::Notification(payload) => {
      let notif = @sql.EventNotification::parse_json(payload) catch {
        error =>
          raise PgListenerError::InvalidPayload(
            channel=self.channel,
            payload~,
            error~,
          )
      }
      NotificationPollResult::Received(notif)
    }
    RawPollOutcome::ServerError(sqlstate, reason) => {
      must_close_conn = true
      raise PgListenerError::ServerError(sqlstate~, reason~)
    }
    RawPollOutcome::ProtocolError(reason) => {
      must_close_conn = true
      raise PgListenerError::ProtocolError(reason~)
    }
    RawPollOutcome::ConnectionError(reason) => {
      must_close_conn = true
      raise PgListenerError::ConnectionError(reason~)
    }
  }
}
