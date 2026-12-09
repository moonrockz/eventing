///|
/// Generated from `bindings/js/wire/vectors.json` by `scripts/ts.mbtx sync-vectors`.
/// Do not edit manually.
pub let golden_vectors_json : String =
  #|{
  #|  "wireVersion": 1,
  #|  "unitOk": {
  #|    "ok": null
  #|  },
  #|  "expectedVersions": {
  #|    "any": {
  #|      "any": {}
  #|    },
  #|    "noStream": {
  #|      "noStream": {}
  #|    },
  #|    "streamExists": {
  #|      "streamExists": {}
  #|    },
  #|    "exactLarge": {
  #|      "exact": "9007199254740993"
  #|    }
  #|  },
  #|  "readDirections": {
  #|    "forward": {
  #|      "forward": {}
  #|    },
  #|    "backward": {
  #|      "backward": {}
  #|    }
  #|  },
  #|  "payloads": {
  #|    "json": {
  #|      "json": {
  #|        "amount": 42,
  #|        "currency": "USD"
  #|      }
  #|    },
  #|    "binary": {
  #|      "binary": {
  #|        "blobIndex": 0,
  #|        "contentType": "application/octet-stream"
  #|      }
  #|    }
  #|  },
  #|  "metadata": {
  #|    "correlationId": "corr-1",
  #|    "causationId": "cause-1",
  #|    "custom": [
  #|      [
  #|        "__proto__",
  #|        "safe"
  #|      ],
  #|      [
  #|        "tenant",
  #|        "acme"
  #|      ]
  #|    ]
  #|  },
  #|  "storedEvent": {
  #|    "eventId": "evt-1",
  #|    "streamId": "account-1",
  #|    "streamType": "account",
  #|    "streamVersion": "9007199254740993",
  #|    "globalPosition": "9223372036854775807",
  #|    "eventType": "Deposited",
  #|    "schemaVersion": 2,
  #|    "recordedAt": "1733700000123",
  #|    "metadata": {
  #|      "correlationId": "corr-1",
  #|      "causationId": "cause-1",
  #|      "custom": [
  #|        [
  #|          "__proto__",
  #|          "safe"
  #|        ],
  #|        [
  #|          "tenant",
  #|          "acme"
  #|        ]
  #|      ]
  #|    },
  #|    "data": {
  #|      "json": {
  #|        "amount": 42,
  #|        "currency": "USD"
  #|      }
  #|    }
  #|  },
  #|  "snapshot": {
  #|    "streamId": "account-1",
  #|    "streamVersion": "10",
  #|    "schemaVersion": 1,
  #|    "payload": {
  #|      "binary": {
  #|        "blobIndex": 0,
  #|        "contentType": "application/octet-stream"
  #|      }
  #|    },
  #|    "recordedAt": "1733700000999"
  #|  },
  #|  "eventStoreErrors": {
  #|    "concurrencyConflictNoActual": {
  #|      "concurrencyConflict": {
  #|        "streamId": "account-1",
  #|        "expected": {
  #|          "noStream": {}
  #|        }
  #|      }
  #|    },
  #|    "concurrencyConflictWithActual": {
  #|      "concurrencyConflict": {
  #|        "streamId": "account-1",
  #|        "expected": {
  #|          "exact": "1"
  #|        },
  #|        "actual": "2"
  #|      }
  #|    },
  #|    "duplicateEventId": {
  #|      "duplicateEventId": {
  #|        "streamId": "account-1",
  #|        "eventId": "evt-1"
  #|      }
  #|    },
  #|    "codecError": {
  #|      "codecError": {
  #|        "payloadMismatch": {
  #|          "eventType": "Deposited",
  #|          "expected": {
  #|            "json": {}
  #|          },
  #|          "actual": {
  #|            "binary": {}
  #|          }
  #|        }
  #|      }
  #|    },
  #|    "invalidStream": {
  #|      "invalidStream": {
  #|        "streamId": "account-1",
  #|        "reason": "closed"
  #|      }
  #|    },
  #|    "storageError": {
  #|      "storageError": {
  #|        "reason": "disk full"
  #|      }
  #|    }
  #|  },
  #|  "codecErrors": {
  #|    "unknownEventType": {
  #|      "unknownEventType": {
  #|        "eventType": "LegacyEvent"
  #|      }
  #|    },
  #|    "payloadMismatch": {
  #|      "payloadMismatch": {
  #|        "eventType": "Deposited",
  #|        "expected": {
  #|          "json": {}
  #|        },
  #|        "actual": {
  #|          "binary": {}
  #|        }
  #|      }
  #|    },
  #|    "malformedPayload": {
  #|      "malformedPayload": {
  #|        "eventType": "Deposited",
  #|        "reason": "missing amount"
  #|      }
  #|    },
  #|    "encodeFailed": {
  #|      "encodeFailed": {
  #|        "reason": "cycle"
  #|      }
  #|    },
  #|    "upcastFailed": {
  #|      "upcastFailed": {
  #|        "eventType": "Deposited",
  #|        "reason": "unsupported v0"
  #|      }
  #|    }
  #|  }
  #|}
