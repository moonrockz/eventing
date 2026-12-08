///|
/// A committed JSONL event line paired with its exact file byte offset and byte length
/// (excluding the terminating line ending) for lazy range reads.
#derive(Eq, Debug)
pub struct ScannedEventRecord {
  priv event : @eventing.StoredEvent[@eventing.Payload]
  priv byte_offset : ByteOffset
  priv byte_length : ByteLength
}

///|
/// Return an isolated copy of the scanned `StoredEvent[Payload]`.
pub fn ScannedEventRecord::event(
  self : ScannedEventRecord,
) -> @eventing.StoredEvent[@eventing.Payload] {
  self.event.map_data(p => p.clone())
}

///|
/// Return the validated absolute starting byte offset of this JSON line in the log file.
pub fn ScannedEventRecord::byte_offset(self : ScannedEventRecord) -> ByteOffset {
  self.byte_offset
}

///|
/// Return the validated UTF-8 byte length of this JSON line (excluding trailing `\r`/`\n`).
pub fn ScannedEventRecord::byte_length(self : ScannedEventRecord) -> ByteLength {
  self.byte_length
}

///|
/// Classification outcome produced by scanning raw JSONL log bytes.
#derive(Eq, Debug)
pub(all) enum LogScanOutcome {
  /// All bytes formed complete valid committed batches with no trailing corruption.
  Complete(
    records~ : ReadOnlyArray[ScannedEventRecord],
    next_offset~ : ByteOffset,
  )
  /// A valid committed prefix was followed at EOF by a truncated line, malformed final line,
  /// invalid UTF-8 tail, or an incomplete multi-event batch.
  TornTail(
    records~ : ReadOnlyArray[ScannedEventRecord],
    valid_prefix_bytes~ : ByteOffset,
    reason~ : String,
  )
  /// A corrupt line or broken batch framing occurred before the end of the file.
  MidFileCorruption(
    line_number~ : Int32,
    byte_offset~ : ByteOffset,
    reason~ : String,
  )
}

///|
priv struct PendingBatchState {
  stream_id : @eventing.StreamId
  expected_size : Int32
  mut next_index : Int32
  records : Array[ScannedEventRecord]
}

///|
/// Scan raw JSONL bytes starting at `base_offset` and classify committed records, recoverable
/// EOF `TornTail`, or fatal `MidFileCorruption`.
///
/// Decodes each `\n`-delimited line independently so invalid UTF-8 or truncated JSON at EOF
/// never invalidates earlier committed lines. Multi-event batches (`"batch":{"index","size"}`)
/// only advance `valid_prefix_bytes` once the final record (`index == size - 1`) is committed.
pub fn scan_log_bytes(
  bytes : BytesView,
  base_offset~ : ByteOffset = ByteOffset::zero(),
) -> LogScanOutcome {
  let total_len = bytes.length()
  if total_len == 0 {
    return LogScanOutcome::Complete(records=[], next_offset=base_offset)
  }
  let committed : Array[ScannedEventRecord] = []
  let mut last_committed_offset = base_offset
  let mut pending : PendingBatchState? = None
  let mut pos = 0
  let mut line_number = 0

  while pos < total_len {
    line_number += 1
    let line_start = pos
    let mut lf_pos = -1
    for i in pos..<total_len {
      if bytes[i] == b'\n' {
        lf_pos = i
        break
      }
    }
    if lf_pos < 0 {
      // Unterminated trailing bytes at EOF.
      return LogScanOutcome::TornTail(
        records=ReadOnlyArray::from_array(committed),
        valid_prefix_bytes=last_committed_offset,
        reason="unterminated trailing line at EOF",
      )
    }
    let next_pos = lf_pos + 1
    let is_last_segment = next_pos == total_len
    let content_end = if lf_pos > line_start && bytes[lf_pos - 1] == b'\r' {
      lf_pos - 1
    } else {
      lf_pos
    }
    let line_bytes = bytes[line_start:content_end]
    let line_start_abs = ByteOffset::{
      value: base_offset.as_int64() + line_start.to_int64(),
    }
    let line_end_abs = ByteOffset::{
      value: base_offset.as_int64() + next_pos.to_int64(),
    }

    let line_text = @utf8.decode(line_bytes) catch {
      err => {
        let reason = "invalid UTF-8 on line \{line_number}: \{@debug.to_string(err)}"
        if is_last_segment {
          return LogScanOutcome::TornTail(
            records=ReadOnlyArray::from_array(committed),
            valid_prefix_bytes=last_committed_offset,
            reason~,
          )
        } else {
          return LogScanOutcome::MidFileCorruption(
            line_number~,
            byte_offset=line_start_abs,
            reason~,
          )
        }
      }
    }

    let decoded = decode_event_line(line_text) catch {
      err => {
        let reason = "malformed JSONL record on line \{line_number}: \{@debug.to_string(err)}"
        if is_last_segment {
          return LogScanOutcome::TornTail(
            records=ReadOnlyArray::from_array(committed),
            valid_prefix_bytes=last_committed_offset,
            reason~,
          )
        } else {
          return LogScanOutcome::MidFileCorruption(
            line_number~,
            byte_offset=line_start_abs,
            reason~,
          )
        }
      }
    }

    let rec = ScannedEventRecord::{
      event: decoded.event(),
      byte_offset: line_start_abs,
      byte_length: ByteLength::{ value: content_end - line_start, },
    }

    match (pending, decoded.batch()) {
      (None, None) => {
        committed.push(rec)
        last_committed_offset = line_end_abs
      }
      (None, Some(bp)) =>
        if bp.index() != 0 {
          return LogScanOutcome::MidFileCorruption(
            line_number~,
            byte_offset=line_start_abs,
            reason="unexpected batch index \{bp.index()} without starting index 0",
          )
        } else {
          pending = Some(PendingBatchState::{
            stream_id: rec.event.stream_id(),
            expected_size: bp.size(),
            next_index: 1,
            records: [rec],
          })
        }
      (Some(state), Some(bp)) =>
        if bp.size() != state.expected_size ||
          bp.index() != state.next_index ||
          rec.event.stream_id() != state.stream_id {
          return LogScanOutcome::MidFileCorruption(
            line_number~,
            byte_offset=line_start_abs,
            reason="broken multi-event batch progression (expected index \{state.next_index} of \{state.expected_size})",
          )
        } else {
          state.records.push(rec)
          state.next_index += 1
          if state.next_index == state.expected_size {
            for r in state.records {
              committed.push(r)
            }
            pending = None
            last_committed_offset = line_end_abs
          }
        }
      (Some(_), None) =>
        return LogScanOutcome::MidFileCorruption(
          line_number~,
          byte_offset=line_start_abs,
          reason="incomplete multi-event batch followed by another event record",
        )
    }

    pos = next_pos
  }

  match pending {
    Some(state) =>
      LogScanOutcome::TornTail(
        records=ReadOnlyArray::from_array(committed),
        valid_prefix_bytes=last_committed_offset,
        reason="incomplete multi-event batch at EOF (saw \{state.next_index} of \{state.expected_size})",
      )
    None =>
      LogScanOutcome::Complete(
        records=ReadOnlyArray::from_array(committed),
        next_offset=last_committed_offset,
      )
  }
}
