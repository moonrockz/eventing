///|
test "SafeFileStem encodes unsafe characters, Windows reserved names, and case differences safely" {
  let slash_stream = @eventing.StreamId("session/Agent:42")
  let stem = @core.SafeFileStem::for_stream(slash_stream)
  assert_true(stem.as_string().has_prefix("session-agent-42--"))
  assert_eq(stem.as_string().length(), "session-agent-42--".length() + 16)
  assert_eq(stem, @core.SafeFileStem::for_stream(slash_stream))

  // Case-only differences never collide on case-insensitive filesystems.
  let upper = @core.SafeFileStem::for_stream(@eventing.StreamId("Session-A"))
  let lower = @core.SafeFileStem::for_stream(@eventing.StreamId("session-a"))
  assert_true(upper != lower)
  assert_true(upper.as_string().has_prefix("session-a--"))
  assert_true(lower.as_string().has_prefix("session-a--"))

  // Windows reserved names always receive `--<16hex>` suffix.
  let con_stem = @core.SafeFileStem::for_stream(@eventing.StreamId("CON"))
  assert_true(con_stem.as_string().has_prefix("con--"))
  assert_true(con_stem.as_string() != "con")

  // Pure punctuation/Unicode falls back to `id--<16hex>`.
  let dots = @core.SafeFileStem::for_projection(
    @eventing.ProjectionName("...///???"),
  )
  assert_true(dots.as_string().has_prefix("id--"))
  assert_eq(dots.as_string().length(), 20)

  // Long 256-char identifier is capped to <= 66 ASCII chars.
  let sb = StringBuilder()
  for _ in 0..<256 {
    sb.write_char('A')
  }
  let long_stem = @core.SafeFileStem::for_stream(
    @eventing.StreamId(sb.to_string()),
  )
  assert_eq(long_stem.as_string().length(), 66)
}
