///|
/// Wire format 1 stores the count once, as the final version of the
/// gap-free prefix. Base64 preserves the application report byte for byte.
#derive(ToJson, FromJson)
priv struct WireArchive {
  format : Int32
  source : String
  locator : String
  stream : String
  through : Int64
  schema : Int32
  summary : String
  prefix_digest : String
  identity : String
}

///|
/// Encode a sealed archive in its canonical storage format.
pub fn Archive::encode(self : Archive) -> String {
  ToJson::to_json(WireArchive::{
    format: 1,
    source: self.source.identity(),
    locator: self.source.locator(),
    stream: self.stream.as_string(),
    through: self.through.to_int64(),
    schema: self.schema.to_int(),
    summary: @base64.encode(self.summary),
    prefix_digest: self.prefix_digest.hex(),
    identity: self.identity.hex(),
  }).stringify()
}

///|
/// Check the record format and recompute the identity from all fields.
/// Before eviction the host must also compare it to a trusted publication
/// and verify the retained events with `Archive::verify`.
pub fn decode(text : String) -> Archive raise ArchiveError {
  let wire : WireArchive = @json.from_json(@json.parse(text)) catch {
    _ => raise InvalidRecord
  }
  if wire.format != 1 {
    raise UnsupportedFormat
  }
  let source = Source(identity=wire.source, locator=wire.locator)
  let stream = @eventing.StreamId(wire.stream) catch {
    _ => raise InvalidRecord
  }
  let through = @eventing.StreamVersion(wire.through) catch {
    _ => raise InvalidPrefix
  }
  let schema = @eventing.SchemaVersion(wire.schema) catch {
    _ => raise UnsupportedSchema
  }
  let summary = @base64.decode(wire.summary) catch { _ => raise InvalidRecord }
  let archive = open_archive(
    source~,
    stream~,
    through~,
    schema~,
    summary~,
    prefix_digest=Digest(wire.prefix_digest),
    trusted_id=Digest(wire.identity),
  )
  if archive.encode() != text {
    raise InvalidRecord
  }
  archive
}
