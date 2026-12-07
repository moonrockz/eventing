///|
/// Generated string that may include normal ASCII, escapes, emoji, and optional U+0000 bytes.
#derive(Debug)
priv struct PayloadTextInput {
  value : String
}

///|
impl @quickcheck.Arbitrary for PayloadTextInput with fn arbitrary(size, rng) {
  let len = rng.next_positive_int() % (if size <= 1 { 1 } else { size.min(16) })
  let alphabet : ReadOnlyArray[Char] = [
    'a', 'b', '0', ' ', '"', '\\', '?', '🎉', '\u{00}', '\n',
  ]
  let sb = StringBuilder()
  for _ in 0..<len {
    sb.write_char(alphabet[rng.next_positive_int() % alphabet.length()])
  }
  { value: sb.to_string(), }
}

///|
impl @quickcheck.Shrink for PayloadTextInput with fn shrink(self) {
  if self.value.is_empty() {
    return [].iter()
  }
  [{ value: "", }].iter()
}

///|
/// Generated valid PostgreSQL connection settings for smart-constructor laws.
#derive(Debug)
priv struct ValidConnInput {
  host : ValidPgIdent
  port : Int32
  user : ValidPgIdent
  password : String
  database : ValidPgIdent
}

///|
impl @quickcheck.Arbitrary for ValidConnInput with fn arbitrary(size, rng) {
  let host : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(size, rng)
  let user : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(size, rng)
  let database : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(size, rng)
  let port = 1 + rng.next_positive_int() % 65535
  let pw_kind = rng.next_positive_int() % 3
  let password = match pw_kind {
    0 => ""
    1 => "s3cr3t!"
    _ => "pass-with-spaces and ? symbols"
  }
  { host, port, user, password, database, }
}

///|
impl @quickcheck.Shrink for ValidConnInput with fn shrink(self) {
  let out : Array[ValidConnInput] = []
  if self.port > 1 {
    out.push({ ..self, port: 1, })
  }
  if !self.password.is_empty() {
    out.push({ ..self, password: "", })
  }
  out.iter()
}

///|
test "law: PgEncodedPayload and PgEncodedMetadata round-trip losslessly across jsonb, json_raw, and binary" {
  @expect.for_all(
    (input : PayloadTextInput) => {
      let json_val : @json.Json = {
        "text": input.value,
        "items": [input.value],
      }
      let payload = @eventing.Payload::Json(json_val)
      let enc = @sql.PgEncodedPayload::from_payload(payload)
      let expected_kind = if @sql.string_contains_nul(input.value) {
        @sql.PgPayloadKind::JsonRaw
      } else {
        @sql.PgPayloadKind::Jsonb
      }
      let dec = @sql.decode_pg_payload(
        payload_kind=enc.kind().as_string(),
        data_json=enc.data_json(),
        data_binary=enc.data_binary(),
        content_type=enc.content_type(),
      )
      let meta = @eventing.EventMetadata::empty().with_custom(
        "note",
        input.value,
      )
      let enc_meta = @sql.PgEncodedMetadata::from_metadata(meta)
      let dec_meta = @sql.decode_pg_metadata(
        correlation_id=enc_meta.correlation_id(),
        causation_id=enc_meta.causation_id(),
        metadata_json=enc_meta.metadata_json(),
        metadata_raw=enc_meta.metadata_raw(),
      )
      @expect.expect_all(s => {
        s.expect(enc.kind()).to_equal(expected_kind)
        s.expect(dec).to_equal(payload)
        s.expect(dec_meta).to_equal(meta)
        s
        .expect(enc_meta.metadata_raw() is Some(_))
        .to_equal(@sql.string_contains_nul(input.value))
      })
    },
    count=120,
    max_size=16,
    seed=20260711UL,
  )
}

///|
test "law: PgConnectionConfig accepts valid settings, redacts password in Show, and rejects invalid ports" {
  @expect.for_all(
    (input : ValidConnInput) => {
      let cfg = @sql.PgConnectionConfig(
        host=input.host.text(),
        port=input.port,
        user=input.user.text(),
        password=input.password,
        database=input.database.text(),
      )
      let shown = Show::to_string(cfg)
      @expect.expect_all(s => {
        s.expect(cfg.host()).to_equal(input.host.text())
        s.expect(cfg.port()).to_equal(input.port)
        s.expect(cfg.user()).to_equal(input.user.text())
        s.expect(cfg.password()).to_equal(input.password)
        s.expect(cfg.database()).to_equal(input.database.text())
        s.expect(shown.contains(":***@")).to_be_true()
        if !input.password.is_empty() {
          s.expect(shown.contains(input.password)).to_be_false()
        }
      })
    },
    count=80,
    max_size=24,
    seed=20260712UL,
  )
  @expect.for_all(
    (bad_offset : Int32) => {
      let mag = (bad_offset.to_int64().abs() % 10_000L).to_int()
      let port = if bad_offset % 2 == 0 { -mag } else { 65536 + mag }
      let rejected = try {
        ignore(
          @sql.PgConnectionConfig(
            host="localhost",
            port~,
            user="postgres",
            database="eventing",
          ),
        )
        false
      } catch {
        @sql.PgConnectionConfigError::InvalidPort(port=p) => p == port
        _ => false
      }
      @expect.expect(rejected).to_be_true()
    },
    count=60,
    max_size=100,
    seed=20260713UL,
  )
}
