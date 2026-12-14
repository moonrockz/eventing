///|
#derive(ToJson, FromJson)
priv struct WireBatch {
  id : String
  stream : String
  version : Int64
  prefix : String
  events : Array[(String, String)]
}

///|
fn to_wire(batch : Batch) -> WireBatch {
  {
    id: batch.id.as_string(),
    stream: batch.stream.as_string(),
    version: batch.base.count(),
    prefix: batch.base.digest,
    events: batch.events
    .iter()
    .map(e => (e.id.as_string(), @base64.encode(e.payload)))
    .collect(),
  }
}

///|
fn from_wire(wire : WireBatch) -> Batch raise {
  guard wire.prefix.length() == 64 &&
    wire.prefix.iter().all(c => c is ('0'..<='9' | 'a'..<='f')) else {
    raise JournalError::InvalidRecord("prefix")
  }
  let base : Prefix = if wire.version == 0L {
    let empty = Prefix::empty()
    guard empty.digest == wire.prefix else {
      raise JournalError::InvalidRecord("empty prefix")
    }
    empty
  } else {
    {
      version: Some(@eventing.StreamVersion(wire.version)),
      digest: wire.prefix,
    }
  }
  let events = wire.events.map(p => {
    Event(@eventing.EventId(p.0), @base64.decode(p.1))
  })
  Batch(BatchId(wire.id), @eventing.StreamId(wire.stream), base, events)
}

///|
/// Encode ordered proposals. File format 1 encodes exact payload bytes in base64.
pub fn encode(batches : ArrayView[Batch]) -> String {
  ToJson::to_json(WireLog::{ format: 1, batches: batches.map(to_wire), }).stringify()
}

///|
/// Decode exactly one canonical versioned record.
pub fn decode(text : String) -> Array[Batch] raise JournalError {
  let result = try {
    let { format: version, batches: wire, } : WireLog = @json.from_json(
      @json.parse(text),
    )
    guard version == 1 else {
      raise JournalError::InvalidRecord("format version")
    }
    wire.map(from_wire)
  } catch {
    _ => raise InvalidRecord("batch encoding")
  }
  guard encode(result) == text else {
    raise InvalidRecord("noncanonical batch")
  }
  result
}

///|
/// A fixed, portable file name independent of the stream's spelling.
pub fn file_name(id : @eventing.StreamId) -> String {
  "s-" + @digest.sha256_hex(@utf8.encode(id.as_string())) + ".json"
}

///|
#derive(ToJson, FromJson)
priv struct WireLog {
  format : Int32
  batches : Array[WireBatch]
}
