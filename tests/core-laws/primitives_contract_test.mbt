///|
/// Four-target contract verification of `contracts/core/v1/primitives.json`
/// against every smart constructor in `pkgs/eventing/`.

///|
fn contract_expect_object(
  value : Json,
  context : String,
) -> Map[String, Json] raise {
  match value {
    Object(obj) => obj
    _ => fail("expected JSON object for \{context}")
  }
}

///|
fn contract_expect_array(value : Json, context : String) -> Array[Json] raise {
  match value {
    Array(arr) => arr
    _ => fail("expected JSON array for \{context}")
  }
}

///|
fn contract_expect_string(value : Json, context : String) -> String raise {
  match value {
    String(s) => s
    _ => fail("expected JSON string for \{context}")
  }
}

///|
fn contract_expect_int(value : Json, context : String) -> Int32 raise {
  match value {
    Number(n, ..) => {
      let min_d = @int.MIN_VALUE.to_double()
      let max_d = @int.MAX_VALUE.to_double()
      if n.is_nan() || n.is_inf() || n < min_d || n > max_d || n.trunc() != n {
        fail("expected exact Int32 JSON integer for \{context}, got \{n}")
      }
      n.to_int()
    }
    _ => fail("expected JSON number for \{context}")
  }
}

///|
fn contract_field(
  obj : Map[String, Json],
  key : String,
  context : String,
) -> Json raise {
  match obj.get(key) {
    Some(v) => v
    None => fail("missing field '\{key}' in \{context}")
  }
}

///|
fn contract_expect_string_array(
  arr : Array[Json],
  context : String,
) -> Array[String] raise {
  let out : Array[String] = []
  for item in arr {
    out.push(contract_expect_string(item, context))
  }
  out
}

///|
fn identifier_result_json(kind : String, input : String) -> Json raise {
  match kind {
    "streamId" =>
      try @eventing.StreamId::StreamId(input) catch {
        @eventing.StreamIdError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.StreamIdError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.StreamIdError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.StreamIdError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "streamType" =>
      try @eventing.StreamType::StreamType(input) catch {
        @eventing.StreamTypeError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.StreamTypeError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.StreamTypeError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.StreamTypeError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "eventId" =>
      try @eventing.EventId::EventId(input) catch {
        @eventing.EventIdError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.EventIdError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.EventIdError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.EventIdError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "eventType" =>
      try @eventing.EventType::EventType(input) catch {
        @eventing.EventTypeError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.EventTypeError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.EventTypeError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.EventTypeError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "correlationId" =>
      try @eventing.CorrelationId::CorrelationId(input) catch {
        @eventing.CorrelationIdError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.CorrelationIdError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.CorrelationIdError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.CorrelationIdError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "causationId" =>
      try @eventing.CausationId::CausationId(input) catch {
        @eventing.CausationIdError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.CausationIdError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.CausationIdError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.CausationIdError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    "projectionName" =>
      try @eventing.ProjectionName::ProjectionName(input) catch {
        @eventing.ProjectionNameError::Empty(..) =>
          Json::object({
            "err": Json::object({ "empty": Json::empty_object() }),
          })
        @eventing.ProjectionNameError::SurroundingWhitespace(..) =>
          Json::object({
            "err": Json::object({
              "surroundingWhitespace": Json::empty_object(),
            }),
          })
        @eventing.ProjectionNameError::ControlCharacter(..) =>
          Json::object({
            "err": Json::object({ "controlCharacter": Json::empty_object() }),
          })
        @eventing.ProjectionNameError::TooLong(max_length~, actual_length~, ..) =>
          Json::object({
            "err": Json::object({
              "tooLong": Json::object({
                "maxLength": Json::number(max_length.to_double()),
                "actualLength": Json::number(actual_length.to_double()),
              }),
            }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.as_string()) })
      }
    _ => fail("unknown identifier kind: \{kind}")
  }
}

///|
fn content_type_result_json(input : String) -> Json {
  try @eventing.ContentType::ContentType(input) catch {
    @eventing.ContentTypeError::Empty(..) =>
      Json::object({ "err": Json::object({ "empty": Json::empty_object() }) })
    @eventing.ContentTypeError::SurroundingWhitespace(..) =>
      Json::object({
        "err": Json::object({ "surroundingWhitespace": Json::empty_object() }),
      })
    @eventing.ContentTypeError::ControlCharacter(..) =>
      Json::object({
        "err": Json::object({ "controlCharacter": Json::empty_object() }),
      })
    @eventing.ContentTypeError::TooLong(max_length~, actual_length~, ..) =>
      Json::object({
        "err": Json::object({
          "tooLong": Json::object({
            "maxLength": Json::number(max_length.to_double()),
            "actualLength": Json::number(actual_length.to_double()),
          }),
        }),
      })
    @eventing.ContentTypeError::InvalidFormat(..) =>
      Json::object({
        "err": Json::object({ "invalidFormat": Json::empty_object() }),
      })
  } noraise {
    v => Json::object({ "ok": Json::string(v.as_string()) })
  }
}

///|
fn positive_int64_result_json(kind : String, value : Int64) -> Json raise {
  match kind {
    "streamVersion" =>
      try @eventing.StreamVersion::StreamVersion(value) catch {
        @eventing.StreamVersionError::NonPositive(..) =>
          Json::object({
            "err": Json::object({ "nonPositive": Json::empty_object() }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.to_int64().to_string()) })
      }
    "globalPosition" =>
      try @eventing.GlobalPosition::GlobalPosition(value) catch {
        @eventing.GlobalPositionError::NonPositive(..) =>
          Json::object({
            "err": Json::object({ "nonPositive": Json::empty_object() }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.to_int64().to_string()) })
      }
    "snapshotVersion" =>
      try @eventing.SnapshotVersion::SnapshotVersion(value) catch {
        @eventing.SnapshotVersionError::NonPositive(..) =>
          Json::object({
            "err": Json::object({ "nonPositive": Json::empty_object() }),
          })
      } noraise {
        v => Json::object({ "ok": Json::string(v.to_int64().to_string()) })
      }
    _ => fail("unknown positiveInt64 kind: \{kind}")
  }
}

///|
fn positive_int32_result_json(kind : String, value : Int32) -> Json raise {
  match kind {
    "schemaVersion" =>
      try @eventing.SchemaVersion::SchemaVersion(value) catch {
        @eventing.SchemaVersionError::NonPositive(..) =>
          Json::object({
            "err": Json::object({ "nonPositive": Json::empty_object() }),
          })
      } noraise {
        v => Json::object({ "ok": Json::number(v.to_int().to_double()) })
      }
    "batchSize" =>
      try @eventing.BatchSize::BatchSize(value) catch {
        @eventing.BatchSizeError::NonPositive(..) =>
          Json::object({
            "err": Json::object({ "nonPositive": Json::empty_object() }),
          })
      } noraise {
        v => Json::object({ "ok": Json::number(v.to_int().to_double()) })
      }
    _ => fail("unknown positiveInt32 kind: \{kind}")
  }
}

///|
test "contracts/core/v1/primitives.json matches all 15 pkgs/eventing smart constructors" {
  let root = contract_expect_object(
    @json.parse(core_primitives_contract_json),
    "primitives.json",
  )
  let id_kinds = contract_expect_string_array(
    contract_expect_array(
      contract_field(root, "identifierKinds", "primitives.json"),
      "identifierKinds",
    ),
    "identifierKind",
  )
  let pos64_kinds = contract_expect_string_array(
    contract_expect_array(
      contract_field(root, "positiveInt64Kinds", "primitives.json"),
      "positiveInt64Kinds",
    ),
    "positiveInt64Kind",
  )
  let pos32_kinds = contract_expect_string_array(
    contract_expect_array(
      contract_field(root, "positiveInt32Kinds", "primitives.json"),
      "positiveInt32Kinds",
    ),
    "positiveInt32Kind",
  )
  let id_samples = contract_expect_array(
    contract_field(root, "identifierSamples", "primitives.json"),
    "identifierSamples",
  )
  let ct_samples = contract_expect_array(
    contract_field(root, "contentTypeSamples", "primitives.json"),
    "contentTypeSamples",
  )
  let pos64_samples = contract_expect_array(
    contract_field(root, "positiveInt64Samples", "primitives.json"),
    "positiveInt64Samples",
  )
  let ts_samples = contract_expect_array(
    contract_field(root, "timestampSamples", "primitives.json"),
    "timestampSamples",
  )
  let pos32_samples = contract_expect_array(
    contract_field(root, "positiveInt32Samples", "primitives.json"),
    "positiveInt32Samples",
  )
  let retry_samples = contract_expect_array(
    contract_field(root, "retryPolicySamples", "primitives.json"),
    "retryPolicySamples",
  )

  let mismatches : Array[String] = []
  for kind in id_kinds {
    for sample_json in id_samples {
      let sample = contract_expect_object(sample_json, "identifierSample")
      let name = contract_expect_string(
        contract_field(sample, "name", "identifierSample"),
        "name",
      )
      let input = contract_expect_string(
        contract_field(sample, "input", name),
        "input",
      )
      let expected = contract_field(sample, "expected", name)
      let actual = identifier_result_json(kind, input)
      if actual != expected {
        mismatches.push(
          "identifier \{kind}/\{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
        )
      }
    }
  }
  for sample_json in ct_samples {
    let sample = contract_expect_object(sample_json, "contentTypeSample")
    let name = contract_expect_string(
      contract_field(sample, "name", "contentTypeSample"),
      "name",
    )
    let input = contract_expect_string(
      contract_field(sample, "input", name),
      "input",
    )
    let expected = contract_field(sample, "expected", name)
    let actual = content_type_result_json(input)
    if actual != expected {
      mismatches.push(
        "contentType \{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
      )
    }
  }
  for kind in pos64_kinds {
    for sample_json in pos64_samples {
      let sample = contract_expect_object(sample_json, "positiveInt64Sample")
      let name = contract_expect_string(
        contract_field(sample, "name", "positiveInt64Sample"),
        "name",
      )
      let input_str = contract_expect_string(
        contract_field(sample, "input", name),
        "input",
      )
      let input = @string.parse_int64(input_str)
      let expected = contract_field(sample, "expected", name)
      let actual = positive_int64_result_json(kind, input)
      if actual != expected {
        mismatches.push(
          "positiveInt64 \{kind}/\{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
        )
      }
    }
  }
  for sample_json in ts_samples {
    let sample = contract_expect_object(sample_json, "timestampSample")
    let name = contract_expect_string(
      contract_field(sample, "name", "timestampSample"),
      "name",
    )
    let input = @string.parse_int64(
      contract_expect_string(contract_field(sample, "input", name), "input"),
    )
    let expected = contract_field(sample, "expected", name)
    let actual = try @eventing.Timestamp::Timestamp(input) catch {
      @eventing.TimestampError::Negative(..) =>
        Json::object({
          "err": Json::object({ "negative": Json::empty_object() }),
        })
      @eventing.TimestampError::Overflow(..) =>
        Json::object({
          "err": Json::object({ "overflow": Json::empty_object() }),
        })
    } noraise {
      v => Json::object({ "ok": Json::string(v.epoch_millis().to_string()) })
    }
    if actual != expected {
      mismatches.push(
        "timestamp \{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
      )
    }
  }
  for kind in pos32_kinds {
    for sample_json in pos32_samples {
      let sample = contract_expect_object(sample_json, "positiveInt32Sample")
      let name = contract_expect_string(
        contract_field(sample, "name", "positiveInt32Sample"),
        "name",
      )
      let input = contract_expect_int(
        contract_field(sample, "input", name),
        "input",
      )
      let expected = contract_field(sample, "expected", name)
      let actual = positive_int32_result_json(kind, input)
      if actual != expected {
        mismatches.push(
          "positiveInt32 \{kind}/\{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
        )
      }
    }
  }
  for sample_json in retry_samples {
    let sample = contract_expect_object(sample_json, "retryPolicySample")
    let name = contract_expect_string(
      contract_field(sample, "name", "retryPolicySample"),
      "name",
    )
    let input = contract_expect_int(
      contract_field(sample, "input", name),
      "input",
    )
    let expected = contract_field(sample, "expected", name)
    let actual = try
      @eventing.RetryPolicy::RetryPolicy(max_attempts=input)
    catch {
      @eventing.RetryPolicyError::NonPositiveMaxAttempts(..) =>
        Json::object({
          "err": Json::object({ "nonPositiveMaxAttempts": Json::empty_object() }),
        })
    } noraise {
      v => Json::object({ "ok": Json::number(v.max_attempts().to_double()) })
    }
    if actual != expected {
      mismatches.push(
        "retryPolicy \{name}: expected \{expected.stringify()}, got \{actual.stringify()}",
      )
    }
  }

  let contract_version = contract_expect_int(
    contract_field(root, "contractVersion", "primitives.json"),
    "contractVersion",
  )
  @expect.expect_all(s => {
    s.expect(contract_version).to_equal(1)
    s
    .expect(id_kinds)
    .to_equal([
      "streamId", "streamType", "eventId", "eventType", "correlationId", "causationId",
      "projectionName",
    ])
    s
    .expect(pos64_kinds)
    .to_equal(["streamVersion", "globalPosition", "snapshotVersion"])
    s.expect(pos32_kinds).to_equal(["schemaVersion", "batchSize"])
    s.expect(retry_samples.length()).to_equal(9)
    s.expect(mismatches).to_equal([])
  })
}
