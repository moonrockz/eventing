///|
test "EventMetadata stores optional tracing IDs and custom attributes immutably" {
  let empty = @eventing.EventMetadata::empty()
  assert_eq(empty.correlation_id(), None)
  assert_eq(empty.causation_id(), None)
  assert_eq(empty.entries(), [])
  assert_eq(empty.get("tenant"), None)
  assert_false(empty.contains("tenant"))
  assert_eq(empty, @eventing.EventMetadata())
  let corr = @eventing.CorrelationId("corr-1")
  let caus = @eventing.CausationId("caus-1")
  let with_trace = empty
    .with_correlation_id(Some(corr))
    .with_causation_id(Some(caus))
    .with_custom("tenant", "acme")
    .with_custom("actor", "alice")
  // Original empty metadata remains unchanged.
  assert_eq(empty.correlation_id(), None)
  assert_eq(empty.causation_id(), None)
  assert_eq(empty.entries(), [])
  // Updated metadata holds tracing IDs and sorted custom entries.
  assert_eq(with_trace.correlation_id(), Some(corr))
  assert_eq(with_trace.causation_id(), Some(caus))
  assert_eq(with_trace.get("tenant"), Some("acme"))
  assert_eq(with_trace.get("actor"), Some("alice"))
  assert_true(with_trace.contains("tenant"))
  assert_eq(with_trace.entries(), [("actor", "alice"), ("tenant", "acme")])
  // Overwriting and removing entries leaves prior snapshots unchanged.
  let updated = with_trace.with_custom("tenant", "globex")
  assert_eq(with_trace.get("tenant"), Some("acme"))
  assert_eq(updated.get("tenant"), Some("globex"))
  let removed = updated.without_custom("actor")
  assert_eq(updated.get("actor"), Some("alice"))
  assert_eq(removed.get("actor"), None)
  assert_eq(removed.entries(), [("tenant", "globex")])
  let cleared = removed.with_correlation_id(None).with_causation_id(None)
  assert_eq(cleared.correlation_id(), None)
  assert_eq(cleared.causation_id(), None)
  assert_eq(removed.correlation_id(), Some(corr))
}

///|
test "EventMetadata isolates caller-owned Map values on entry and exit" {
  let input : Map[String, String] = Map([
    ("region", "us-east"),
    ("tenant", "acme"),
  ])
  let meta = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-iso"),
    causation_id=@eventing.CausationId("caus-iso"),
    custom=input,
  )
  // Mutating the input map after construction cannot alter EventMetadata.
  input["region"] = "eu-west"
  input["injected"] = "bad"
  assert_eq(meta.get("region"), Some("us-east"))
  assert_eq(meta.get("injected"), None)
  assert_eq(meta.entries(), [("region", "us-east"), ("tenant", "acme")])
  // Mutating the map returned by to_map cannot alter EventMetadata.
  let exported = meta.to_map()
  exported["tenant"] = "tampered"
  exported["extra"] = "noise"
  assert_eq(meta.get("tenant"), Some("acme"))
  assert_eq(meta.get("extra"), None)
  assert_eq(meta.entries(), [("region", "us-east"), ("tenant", "acme")])
}

///|
test "EventMetadata equality is independent of custom entry insertion order" {
  let m1 = @eventing.EventMetadata::empty()
    .with_custom("b", "2")
    .with_custom("a", "1")
  let m2 = @eventing.EventMetadata::empty()
    .with_custom("a", "1")
    .with_custom("b", "2")
  assert_eq(m1, m2)
  assert_eq(m1.entries(), m2.entries())
}
