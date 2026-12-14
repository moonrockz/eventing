///|
/// Reserve the exact encoded growth of each accepted batch in the current
/// draft. The log wrapper and manifest digest are fixed-width. Adding an
/// existing stream therefore grows only its batch array by a comma and the
/// new record. A new stream additionally claims a file and a manifest row.
fn Journal::reservations(
  self : Journal,
  revision : Revision,
) -> ((@journal.Batch) -> Bool) raise {
  let files = self.files(revision)
  let sizes = Map([])
  let mut total = 0
  for path, text in files {
    let size = @utf8.encode(text).length()
    sizes[path] = size
    total += size
  }
  let mut manifest = sizes["manifest.json"]
  let mut count = revision.history.streams().length()
  let wrapper = @utf8.encode(@journal.encode([])).length()
  let digest = @journal.Prefix::empty().digest
  batch => {
    let name = @journal.file_name(batch.stream)
    let size = @utf8.encode(@journal.encode([batch])).length()
    match sizes.get(name) {
      Some(previous) => {
        let growth = size - wrapper + 1
        guard previous + growth <= max_blob && total + growth <= max_total else {
          return false
        }
        sizes[name] = previous + growth
        total += growth
      }
      None => {
        let row = ToJson::to_json((batch.stream.as_string(), digest)).stringify()
        let extra = @utf8.encode(row).length() +
          (if count == 0 { 0 } else { 1 })
        guard sizes.length() < max_files &&
          size <= max_blob &&
          manifest + extra <= max_blob &&
          total + size + extra <= max_total else {
          return false
        }
        sizes[name] = size
        total += size + extra
        manifest += extra
        count += 1
      }
    }
    true
  }
}
