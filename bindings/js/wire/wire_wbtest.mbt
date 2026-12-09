///|
fn[T] is_err_opt(f : () -> T raise WireDecodeError) -> Bool {
  (Some(f()) catch { _ => None }) is None
}

///|
test "parse_int64_decimal handles exact boundaries and rejects overflow" {
  assert_eq(parse_int64_decimal("0", field="v"), 0L)
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      parse_int64_decimal("-0", field="v")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      parse_int64_decimal("01", field="v")
    }),
  )
  assert_eq(
    parse_int64_decimal("9223372036854775807", field="v"),
    9223372036854775807L,
  )
  assert_eq(
    parse_int64_decimal("-9223372036854775808", field="v"),
    -9223372036854775808L,
  )
  assert_eq(
    parse_int64_decimal("9007199254740993", field="v"),
    9007199254740993L,
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      parse_int64_decimal("9223372036854775808", field="v")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      parse_int64_decimal("-9223372036854775809", field="v")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      parse_int64_decimal("+1", field="v")
    }),
  )
}

///|
test "expect_int32 rejects floats, NaN, and out-of-range numbers" {
  assert_eq(expect_int32(Json::number(0.0), field="n"), 0)
  assert_eq(expect_int32(Json::number(2147483647.0), field="n"), 2147483647)
  assert_eq(expect_int32(Json::number(-2147483648.0), field="n"), -2147483648)
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      expect_int32(Json::number(1.5), field="n")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      expect_int32(Json::number(2147483648.0), field="n")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      expect_int32(Json::number(-2147483649.0), field="n")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      expect_int32(Json::number(@double.not_a_number), field="n")
    }),
  )
  assert_true(
    is_err_opt(fn() raise WireDecodeError {
      expect_int32(Json::number(@double.infinity), field="n")
    }),
  )
}

///|
test "double encoding preserves non-finite IEEE-754 sentinels" {
  assert_eq(encode_double(1.25), Json::number(1.25))
  assert_eq(encode_double(@double.not_a_number), Json::string("NaN"))
  assert_eq(encode_double(@double.infinity), Json::string("Infinity"))
  assert_eq(encode_double(@double.neg_infinity), Json::string("-Infinity"))
  let nan = expect_double(Json::string("NaN"), field="d")
  assert_true(nan != nan)
  assert_eq(
    expect_double(Json::string("Infinity"), field="d"),
    @double.infinity,
  )
  assert_eq(
    expect_double(Json::string("-Infinity"), field="d"),
    @double.neg_infinity,
  )
}

///|
test "WireReply::ok_unit encodes explicit null under ok" {
  let reply = WireReply::ok_unit()
  assert_eq(reply.json, "{\"ok\":null}")
  assert_eq(reply.blobs.length(), 0)
}
