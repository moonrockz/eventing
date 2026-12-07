///|
fn make_pipe_listener(
  channel : @sql.PgChannelName,
) -> (PgNotificationListener, @io.PipeWrite, @io.PipeRead) {
  let (to_client, from_server) = @io.pipe()
  let (to_server, from_client) = @io.pipe()
  let wire = @moonpostgres.PgWire::pipe(to_client, from_client)
  let listener = PgNotificationListener::{
    conn: None,
    wire,
    channel,
    backend_pid: 7777,
    closed: false,
    transport_closed: false,
    waiting: false,
    close_cond: @cond_var.Cond(),
    wait_done_cond: @cond_var.Cond(),
  }
  (listener, from_server, to_server)
}

///|
fn encode_be_i32(n : Int32) -> Bytes {
  Bytes::from_array([
    ((n >> 24) & 0xff).to_byte(),
    ((n >> 16) & 0xff).to_byte(),
    ((n >> 8) & 0xff).to_byte(),
    (n & 0xff).to_byte(),
  ])
}

///|
fn build_pg_frame(tag : Byte, body : Bytes) -> Bytes {
  let buf = Buffer()
  buf.write_byte(tag)
  buf.write_bytesview(encode_be_i32(body.length() + 4)[:])
  buf.write_bytesview(body[:])
  buf.to_bytes()
}

///|
fn build_notification_frame(
  pid : Int32,
  channel : String,
  payload : String,
) -> Bytes {
  let buf = Buffer()
  buf.write_bytesview(encode_be_i32(pid)[:])
  buf.write_bytesview(@utf8.encode(channel)[:])
  buf.write_byte(b'\x00')
  buf.write_bytesview(@utf8.encode(payload)[:])
  buf.write_byte(b'\x00')
  build_pg_frame(b'A', buf.to_bytes())
}

///|
fn build_param_status_frame(key : String, value : String) -> Bytes {
  let buf = Buffer()
  buf.write_bytesview(@utf8.encode(key)[:])
  buf.write_byte(b'\x00')
  buf.write_bytesview(@utf8.encode(value)[:])
  buf.write_byte(b'\x00')
  build_pg_frame(b'S', buf.to_bytes())
}

///|
fn build_error_response_frame(sqlstate : String, message : String) -> Bytes {
  let buf = Buffer()
  buf.write_byte(b'C')
  buf.write_bytesview(@utf8.encode(sqlstate)[:])
  buf.write_byte(b'\x00')
  buf.write_byte(b'M')
  buf.write_bytesview(@utf8.encode(message)[:])
  buf.write_byte(b'\x00')
  buf.write_byte(b'\x00')
  build_pg_frame(b'E', buf.to_bytes())
}

///|
async test "PgNotificationListener skips non-A frames, handles TimedOut cleanly, and decodes EventNotification" {
  let channel = @sql.PgChannelName("banking_events")
  let (listener, server_out, server_in) = make_pipe_listener(channel)
  defer server_out.close()
  defer server_in.close()

  assert_eq(listener.channel(), channel)
  assert_eq(listener.backend_pid(), 7777)
  assert_false(listener.is_closed())

  // 1. Finite timeout on idle connection returns TimedOut and leaves connection open & usable.
  let res0 = listener.next_notification(timeout=Some(@sql.DurationMillis(40L)))
  assert_eq(res0, NotificationPollResult::TimedOut)
  assert_false(listener.is_closed())

  // 2. Send ParameterStatus ('S'), another channel's 'A', then matching channel's 'A'.
  let expected = @sql.EventNotification(
    stream_id=@eventing.StreamId("account-42"),
    stream_type=Some(@eventing.StreamType("account")),
    last_global_position=@eventing.GlobalPosition(17L),
    event_count=@eventing.BatchSize(2),
  )
  let frames = Buffer()
  frames.write_bytesview(
    build_param_status_frame("application_name", "test")[:],
  )
  frames.write_bytesview(
    build_notification_frame(100, "other_channel", "{\"ignored\":true}")[:],
  )
  frames.write_bytesview(
    build_notification_frame(101, "banking_events", expected.to_json_string())[:],
  )
  let bytes_to_send = frames.to_bytes()
  let mut res1 : NotificationPollResult? = None
  @async.with_task_group(group => {
    group.spawn_bg(() => (server_out : &@io.Writer).write(bytes_to_send))
    res1 = Some(
      listener.next_notification(timeout=Some(@sql.DurationMillis(500L))),
    )
  })
  assert_eq(res1, Some(NotificationPollResult::Received(expected)))

  // 3. Explicit close transitions listener cleanly and subsequent poll returns Closed.
  listener.close()
  assert_true(listener.is_closed())
  assert_eq(
    listener.next_notification(timeout=Some(@sql.DurationMillis(50L))),
    NotificationPollResult::Closed,
  )
}

///|
async test "PgNotificationListener::close unblocks an active next_notification wait promptly" {
  let channel = @sql.PgChannelName("close_events")
  let (listener, server_out, server_in) = make_pipe_listener(channel)
  defer server_out.close()
  defer server_in.close()

  let mut poll_result : NotificationPollResult? = None
  @async.with_task_group(group => {
    group.spawn_bg(() => poll_result = Some(listener.next_notification()))
    @async.sleep(30)
    listener.close()
  })
  assert_eq(poll_result, Some(NotificationPollResult::Closed))
  assert_true(listener.is_closed())
}

///|
async test "PgNotificationListener external task cancellation closes dedicated PgConn via cancel-safe defer" {
  let channel = @sql.PgChannelName("cancel_events")
  let (listener, server_out, server_in) = make_pipe_listener(channel)
  defer server_out.close()
  defer server_in.close()

  @async.with_task_group(group => {
    let waiter = group.spawn(allow_failure=true, () => {
      ignore(listener.next_notification())
    })
    @async.sleep(30)
    waiter.cancel()
    ignore(@async.handle_cancellation(() => waiter.wait()) catch { _ => None })
  })
  // External cancellation must close the dedicated PgConn so half-read frames cannot leak.
  assert_true(listener.is_closed())
  assert_eq(
    listener.next_notification(timeout=Some(@sql.DurationMillis(50L))),
    NotificationPollResult::Closed,
  )
}

///|
async test "PgNotificationListener closes connection when timeout interrupts a partial frame" {
  let channel = @sql.PgChannelName("partial_events")
  let (listener, server_out, server_in) = make_pipe_listener(channel)
  defer server_out.close()
  defer server_in.close()

  // Write only the first 3 bytes of a NotificationResponse frame and stall.
  let full_frame = build_notification_frame(
    100, "partial_events", "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":1}",
  )
  let partial = full_frame[:3].to_owned()
  let mut got_protocol_err = false
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      (server_out : &@io.Writer).write(partial)
    })
    got_protocol_err = try {
      ignore(listener.next_notification(timeout=Some(@sql.DurationMillis(50L))))
      false
    } catch {
      PgListenerError::ProtocolError(_) => true
      _ => false
    }
  })
  assert_true(got_protocol_err)
  // Connection MUST be closed so no subsequent call can read from the half-consumed wire stream.
  assert_true(listener.is_closed())
}

///|
async test "PgNotificationListener maps ServerError and InvalidPayload into typed PgListenerError" {
  // 1. ServerError ('E')
  let ch1 = @sql.PgChannelName("err_events")
  let (l1, out1, in1) = make_pipe_listener(ch1)
  defer out1.close()
  defer in1.close()
  let err_frame = build_error_response_frame("57P01", "terminating connection")
  let mut got_server_err = false
  @async.with_task_group(group => {
    group.spawn_bg(() => (out1 : &@io.Writer).write(err_frame))
    got_server_err = try {
      ignore(l1.next_notification(timeout=Some(@sql.DurationMillis(200L))))
      false
    } catch {
      PgListenerError::ServerError(sqlstate~, reason~) =>
        sqlstate == Some(@sql.SqlState("57P01")) &&
        reason == "terminating connection"
      _ => false
    }
  })
  assert_true(got_server_err)
  assert_true(l1.is_closed())

  // 2. InvalidPayload ('A' with bad JSON)
  let ch2 = @sql.PgChannelName("bad_payload_events")
  let (l2, out2, in2) = make_pipe_listener(ch2)
  defer out2.close()
  defer in2.close()
  let bad_frame = build_notification_frame(
    200, "bad_payload_events", "{\"stream_id\":\"\"}",
  )
  let mut got_invalid = false
  @async.with_task_group(group => {
    group.spawn_bg(() => (out2 : &@io.Writer).write(bad_frame))
    got_invalid = try {
      ignore(l2.next_notification(timeout=Some(@sql.DurationMillis(200L))))
      false
    } catch {
      PgListenerError::InvalidPayload(channel~, ..) => channel == ch2
      _ => false
    }
  })
  assert_true(got_invalid)
  l2.close()
}

///|
async test "PgNotificationListener preserves ConnectionError on mid-frame EOF and rejects Int32::MIN frame length safely" {
  // 1. Mid-frame EOF must surface ConnectionError (not be overwritten as ProtocolError) and close.
  let ch_eof = @sql.PgChannelName("eof_events")
  let (l_eof, out_eof, in_eof) = make_pipe_listener(ch_eof)
  defer in_eof.close()
  let full = build_notification_frame(
    300, "eof_events", "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":1}",
  )
  let truncated = full[:7].to_owned()
  let mut got_conn_err = false
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      (out_eof : &@io.Writer).write(truncated)
      out_eof.close()
    })
    got_conn_err = try {
      ignore(l_eof.next_notification(timeout=Some(@sql.DurationMillis(500L))))
      false
    } catch {
      PgListenerError::ConnectionError(_) => true
      _ => false
    }
  })
  assert_true(got_conn_err)
  assert_true(l_eof.is_closed())

  // 2. Corrupted Int32::MIN (-2147483648 = 0x80000000) frame length must raise ProtocolError
  // without signed underflow or huge allocation.
  let ch_bad_len = @sql.PgChannelName("bad_len_events")
  let (l_bad, out_bad, in_bad) = make_pipe_listener(ch_bad_len)
  defer out_bad.close()
  defer in_bad.close()
  let bad_header = Bytes::from_array([b'A', b'\x80', b'\x00', b'\x00', b'\x00'])
  let mut got_proto_err = false
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      (out_bad : &@io.Writer).write(bad_header)
    })
    got_proto_err = try {
      ignore(l_bad.next_notification(timeout=Some(@sql.DurationMillis(500L))))
      false
    } catch {
      PgListenerError::ProtocolError(_) => true
      _ => false
    }
  })
  assert_true(got_proto_err)
  assert_true(l_bad.is_closed())
}
