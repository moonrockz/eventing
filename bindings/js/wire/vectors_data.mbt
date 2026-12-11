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
  #|  "readStreamOptions": {
  #|    "fromVersion": "5",
  #|    "direction": {
  #|      "backward": {}
  #|    },
  #|    "batchSize": 50
  #|  },
  #|  "readAllOptions": {
  #|    "afterPosition": "9007199254740993",
  #|    "streamType": "account",
  #|    "batchSize": 25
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
  #|  "appendResult": {
  #|    "streamId": "account-1",
  #|    "nextExpectedVersion": "9007199254740993",
  #|    "lastGlobalPosition": "9223372036854775807",
  #|    "recordedEvents": [
  #|      {
  #|        "eventId": "evt-1",
  #|        "streamId": "account-1",
  #|        "streamType": "account",
  #|        "streamVersion": "9007199254740993",
  #|        "globalPosition": "9223372036854775807",
  #|        "eventType": "Deposited",
  #|        "schemaVersion": 2,
  #|        "recordedAt": "1733700000123",
  #|        "metadata": {
  #|          "correlationId": "corr-1",
  #|          "causationId": "cause-1",
  #|          "custom": [
  #|            [
  #|              "__proto__",
  #|              "safe"
  #|            ],
  #|            [
  #|              "tenant",
  #|              "acme"
  #|            ]
  #|          ]
  #|        },
  #|        "data": {
  #|          "json": {
  #|            "amount": 42,
  #|            "currency": "USD"
  #|          }
  #|        }
  #|      }
  #|    ]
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
  #|  "snapshotPolicies": {
  #|    "never": {
  #|      "never": {}
  #|    },
  #|    "always": {
  #|      "always": {}
  #|    },
  #|    "every": {
  #|      "every": {
  #|        "interval": 100
  #|      }
  #|    }
  #|  },
  #|  "primitiveErrors": {
  #|    "streamIdEmpty": {
  #|      "empty": {
  #|        "input": ""
  #|      }
  #|    },
  #|    "streamVersionNonPositive": {
  #|      "nonPositive": {
  #|        "value": "0"
  #|      }
  #|    },
  #|    "timestampNegative": {
  #|      "negative": {
  #|        "epochMillis": "-1"
  #|      }
  #|    },
  #|    "batchSizeNonPositive": {
  #|      "nonPositive": {
  #|        "value": 0
  #|      }
  #|    }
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
  #|  },
  #|  "indexeddb": {
  #|    "durability": {
  #|      "strict": {
  #|        "strict": {}
  #|      },
  #|      "relaxed": {
  #|        "relaxed": {}
  #|      },
  #|      "default": {
  #|        "default": {}
  #|      }
  #|    },
  #|    "closeReasons": {
  #|      "explicit": {
  #|        "explicit": {}
  #|      },
  #|      "versionChange": {
  #|        "versionChange": {}
  #|      },
  #|      "abnormal": {
  #|        "abnormal": {}
  #|      }
  #|    },
  #|    "projectionValues": {
  #|      "json": {
  #|        "json": {
  #|          "balance": 100
  #|        }
  #|      },
  #|      "binary": {
  #|        "binary": {
  #|          "blobIndex": 0
  #|        }
  #|      }
  #|    },
  #|    "projectionOps": {
  #|      "put": {
  #|        "put": {
  #|          "store": "balances",
  #|          "key": "acct-1",
  #|          "value": {
  #|            "json": {
  #|              "balance": 100
  #|            }
  #|          }
  #|        }
  #|      },
  #|      "delete": {
  #|        "delete": {
  #|          "store": "balances",
  #|          "key": "acct-1"
  #|        }
  #|      }
  #|    },
  #|    "openErrors": {
  #|      "unavailable": {
  #|        "unavailable": {
  #|          "reason": "indexedDB missing"
  #|        }
  #|      },
  #|      "versionTooLow": {
  #|        "versionTooLow": {
  #|          "requested": "1",
  #|          "existing": "2"
  #|        }
  #|      }
  #|    }
  #|  },
  #|  "jsonl": {
  #|    "layouts": {
  #|      "singleLog": {
  #|        "singleLog": {}
  #|      },
  #|      "perStream": {
  #|        "perStream": {}
  #|      }
  #|    },
  #|    "syncPolicies": {
  #|      "noSync": {
  #|        "noSync": {}
  #|      },
  #|      "data": {
  #|        "data": {}
  #|      },
  #|      "full": {
  #|        "full": {}
  #|      }
  #|    },
  #|    "recoveryPolicies": {
  #|      "repairTornTail": {
  #|        "repairTornTail": {}
  #|      },
  #|      "strict": {
  #|        "strict": {}
  #|      }
  #|    },
  #|    "openErrors": {
  #|      "layoutMismatch": {
  #|        "layoutMismatch": {
  #|          "expected": {
  #|            "perStream": {}
  #|          },
  #|          "found": {
  #|            "singleLog": {}
  #|          }
  #|        }
  #|      },
  #|      "ioError": {
  #|        "ioError": {
  #|          "reason": "permission denied"
  #|        }
  #|      }
  #|    }
  #|  },
  #|  "sqlite": {
  #|    "journalModes": {
  #|      "wal": {
  #|        "wal": {}
  #|      },
  #|      "delete": {
  #|        "delete": {}
  #|      }
  #|    },
  #|    "values": {
  #|      "null": {
  #|        "null": {}
  #|      },
  #|      "bool": {
  #|        "bool": true
  #|      },
  #|      "int": {
  #|        "int": 42
  #|      },
  #|      "int64": {
  #|        "int64": "9007199254740993"
  #|      },
  #|      "doubleFinite": {
  #|        "double": 3.5
  #|      },
  #|      "doubleNaN": {
  #|        "double": "NaN"
  #|      },
  #|      "doubleInfinity": {
  #|        "double": "Infinity"
  #|      },
  #|      "doubleNegInfinity": {
  #|        "double": "-Infinity"
  #|      },
  #|      "text": {
  #|        "text": "hello"
  #|      },
  #|      "blob": {
  #|        "blob": {
  #|          "blobIndex": 0
  #|        }
  #|      },
  #|      "time": {
  #|        "time": "2026-12-09T00:00:00Z"
  #|      },
  #|      "numeric": {
  #|        "numeric": "123.45"
  #|      },
  #|      "uuid": {
  #|        "uuid": {
  #|          "blobIndex": 0
  #|        }
  #|      },
  #|      "json": {
  #|        "json": "{\"k\":1}"
  #|      },
  #|      "array": {
  #|        "array": [
  #|          {
  #|            "text": "a"
  #|          },
  #|          {
  #|            "null": {}
  #|          }
  #|        ]
  #|      }
  #|    },
  #|    "openErrors": {
  #|      "unsupportedTargetStorage": {
  #|        "unsupportedTargetStorage": {
  #|          "target": "js",
  #|          "reason": "in-memory only on js"
  #|        }
  #|      },
  #|      "driverError": {
  #|        "driverError": {
  #|          "reason": "missing peer"
  #|        }
  #|      }
  #|    }
  #|  },
  #|  "postgres": {
  #|    "connectionConfig": {
  #|      "host": "127.0.0.1",
  #|      "port": 5432,
  #|      "user": "eventing",
  #|      "password": "secret",
  #|      "database": "eventing_test"
  #|    },
  #|    "poolConfig": {
  #|      "minConnections": 1,
  #|      "maxConnections": 16,
  #|      "acquireTimeoutMillis": "30000"
  #|    },
  #|    "clockModes": {
  #|      "system": {
  #|        "system": {}
  #|      },
  #|      "fixed": {
  #|        "fixed": {
  #|          "epochMillis": "1733700000123"
  #|        }
  #|      },
  #|      "custom": {
  #|        "custom": {
  #|          "initialMillis": "1733700000456"
  #|        }
  #|      }
  #|    },
  #|    "storeConfig": {
  #|      "clockMode": {
  #|        "fixed": {
  #|          "epochMillis": "1733700000123"
  #|        }
  #|      },
  #|      "schema": "eventing_app",
  #|      "tablePrefix": "mt_",
  #|      "notifyChannel": "eventing_events",
  #|      "pool": {
  #|        "minConnections": 1,
  #|        "maxConnections": 16,
  #|        "acquireTimeoutMillis": "30000"
  #|      }
  #|    },
  #|    "txSnapshot": {
  #|      "xmin": "9007199254740993",
  #|      "xmax": "18446744073709551615"
  #|    },
  #|    "eventNotification": {
  #|      "streamId": "account-1",
  #|      "streamType": "account",
  #|      "lastGlobalPosition": "9007199254740993",
  #|      "eventCount": 3
  #|    },
  #|    "gapPolicy": {
  #|      "stallWarningThresholdMillis": "5000",
  #|      "maxGapSpan": 500
  #|    },
  #|    "pendingGap": {
  #|      "missingFrom": "42",
  #|      "observedAt": "1733700000123",
  #|      "observedXmax": "9007199254740995"
  #|    },
  #|    "skippedGap": {
  #|      "from": "42",
  #|      "through": "45"
  #|    },
  #|    "catchUpStatuses": {
  #|      "caughtUp": {
  #|        "caughtUp": {}
  #|      },
  #|      "delivered": {
  #|        "delivered": {}
  #|      },
  #|      "advancedPastPermanentGap": {
  #|        "advancedPastPermanentGap": {
  #|          "skipped": {
  #|            "from": "42",
  #|            "through": "45"
  #|          }
  #|        }
  #|      },
  #|      "holdingGap": {
  #|        "holdingGap": {
  #|          "missingFrom": "42",
  #|          "observedXmax": "9007199254740995"
  #|        }
  #|      },
  #|      "waitingForActiveWriters": {
  #|        "waitingForActiveWriters": {
  #|          "missingFrom": "42",
  #|          "elapsedMs": "5001"
  #|        }
  #|      }
  #|    },
  #|    "params": {
  #|      "null": {
  #|        "null": {}
  #|      },
  #|      "bool": {
  #|        "bool": true
  #|      },
  #|      "int": {
  #|        "int": 42
  #|      },
  #|      "int64": {
  #|        "int64": "9007199254740993"
  #|      },
  #|      "doubleFinite": {
  #|        "double": 3.5
  #|      },
  #|      "doubleNaN": {
  #|        "double": "NaN"
  #|      },
  #|      "doubleInfinity": {
  #|        "double": "Infinity"
  #|      },
  #|      "doubleNegInfinity": {
  #|        "double": "-Infinity"
  #|      },
  #|      "text": {
  #|        "text": "hello"
  #|      },
  #|      "bytes": {
  #|        "bytes": {
  #|          "blobIndex": 0
  #|        }
  #|      },
  #|      "json": {
  #|        "json": {
  #|          "amount": 42,
  #|          "nested": [
  #|            true,
  #|            null
  #|          ]
  #|        }
  #|      },
  #|      "array": {
  #|        "array": [
  #|          {
  #|            "text": "a"
  #|          },
  #|          {
  #|            "int": 7
  #|          }
  #|        ]
  #|      }
  #|    },
  #|    "rawSql": "SELECT * FROM docs WHERE payload ? $1 AND label = 'ok?'",
  #|    "pgSql": "SELECT * FROM docs WHERE payload ?? $1 AND label = 'ok?'",
  #|    "pgQuery": {
  #|      "sql": "SELECT * FROM docs WHERE id = $1 AND payload ?? $2",
  #|      "params": [
  #|        {
  #|          "text": "doc-1"
  #|        },
  #|        {
  #|          "text": "amount"
  #|        }
  #|      ]
  #|    },
  #|    "statements": {
  #|      "query": {
  #|        "query": {
  #|          "sql": "SELECT * FROM docs WHERE id = $1 AND payload ?? $2",
  #|          "params": [
  #|            {
  #|              "text": "doc-1"
  #|            },
  #|            {
  #|              "text": "amount"
  #|            }
  #|          ]
  #|        }
  #|      },
  #|      "rawSql": {
  #|        "rawSql": {
  #|          "sql": "SELECT * FROM docs WHERE payload ? $1",
  #|          "params": [
  #|            {
  #|              "text": "amount"
  #|            }
  #|          ]
  #|        }
  #|      },
  #|      "prepared": {
  #|        "prepared": {
  #|          "sql": "SELECT * FROM docs WHERE payload ?? $1",
  #|          "params": [
  #|            {
  #|              "text": "amount"
  #|            }
  #|          ]
  #|        }
  #|      }
  #|    },
  #|    "dbValues": {
  #|      "null": {
  #|        "null": {}
  #|      },
  #|      "bool": {
  #|        "bool": true
  #|      },
  #|      "int": {
  #|        "int": 42
  #|      },
  #|      "int64": {
  #|        "int64": "9007199254740993"
  #|      },
  #|      "doubleFinite": {
  #|        "double": 3.5
  #|      },
  #|      "doubleNaN": {
  #|        "double": "NaN"
  #|      },
  #|      "doubleInfinity": {
  #|        "double": "Infinity"
  #|      },
  #|      "doubleNegInfinity": {
  #|        "double": "-Infinity"
  #|      },
  #|      "text": {
  #|        "text": "hello"
  #|      },
  #|      "blob": {
  #|        "blob": {
  #|          "blobIndex": 0
  #|        }
  #|      },
  #|      "time": {
  #|        "time": "2026-12-09T00:00:00Z"
  #|      },
  #|      "numeric": {
  #|        "numeric": "123.45"
  #|      },
  #|      "uuid": {
  #|        "uuid": {
  #|          "blobIndex": 0
  #|        }
  #|      },
  #|      "json": {
  #|        "json": "{\"k\":1}"
  #|      },
  #|      "array": {
  #|        "array": [
  #|          {
  #|            "text": "a"
  #|          },
  #|          {
  #|            "null": {}
  #|          }
  #|        ]
  #|      }
  #|    },
  #|    "dbRow": {
  #|      "columns": [
  #|        "id",
  #|        "payload"
  #|      ],
  #|      "values": [
  #|        {
  #|          "int64": "9007199254740993"
  #|        },
  #|        {
  #|          "blob": {
  #|            "blobIndex": 0
  #|          }
  #|        }
  #|      ]
  #|    },
  #|    "execResult": {
  #|      "rowsAffected": "3",
  #|      "lastInsertId": "0"
  #|    },
  #|    "leaseAcquisitions": {
  #|      "acquired": {
  #|        "acquired": {
  #|          "handleId": "1001",
  #|          "backendPid": 4242,
  #|          "lockKey": "-9007199254740993"
  #|        }
  #|      },
  #|      "alreadyHeld": {
  #|        "alreadyHeld": {}
  #|      }
  #|    },
  #|    "notificationPollResults": {
  #|      "received": {
  #|        "received": {
  #|          "streamId": "account-1",
  #|          "streamType": "account",
  #|          "lastGlobalPosition": "9007199254740993",
  #|          "eventCount": 3
  #|        }
  #|      },
  #|      "timedOut": {
  #|        "timedOut": {}
  #|      },
  #|      "closed": {
  #|        "closed": {}
  #|      }
  #|    },
  #|    "gapCatchUpSummary": {
  #|      "eventsProcessed": 7,
  #|      "lastPosition": "9007199254740993",
  #|      "status": {
  #|        "advancedPastPermanentGap": {
  #|          "skipped": {
  #|            "from": "42",
  #|            "through": "45"
  #|          }
  #|        }
  #|      }
  #|    },
  #|    "coordinatorErrors": {
  #|      "connectionError": {
  #|        "connectionError": {
  #|          "reason": "connection refused"
  #|        }
  #|      },
  #|      "serverErrorWithSqlState": {
  #|        "serverError": {
  #|          "sqlstate": "23505",
  #|          "reason": "duplicate key"
  #|        }
  #|      },
  #|      "serverErrorNoSqlState": {
  #|        "serverError": {
  #|          "reason": "server error"
  #|        }
  #|      },
  #|      "protocolError": {
  #|        "protocolError": {
  #|          "reason": "unexpected frame"
  #|        }
  #|      },
  #|      "leaseAlreadyReleased": {
  #|        "leaseAlreadyReleased": {
  #|          "lockKey": "-9007199254740993"
  #|        }
  #|      }
  #|    },
  #|    "listenerErrors": {
  #|      "connectionError": {
  #|        "connectionError": {
  #|          "reason": "connection reset"
  #|        }
  #|      },
  #|      "serverError": {
  #|        "serverError": {
  #|          "sqlstate": "57P01",
  #|          "reason": "admin shutdown"
  #|        }
  #|      },
  #|      "protocolError": {
  #|        "protocolError": {
  #|          "reason": "unexpected message"
  #|        }
  #|      },
  #|      "invalidPayload": {
  #|        "invalidPayload": {
  #|          "channel": "eventing_events",
  #|          "payload": "not-json",
  #|          "error": {
  #|            "invalidJson": {
  #|              "input": "not-json",
  #|              "reason": "syntax error"
  #|            }
  #|          }
  #|        }
  #|      },
  #|      "concurrentWait": {
  #|        "concurrentWait": {}
  #|      }
  #|    },
  #|    "configErrors": {
  #|      "emptyIdentifier": {
  #|        "emptyIdentifier": {
  #|          "field": {
  #|            "schema": {}
  #|          },
  #|          "input": ""
  #|        }
  #|      },
  #|      "nonPositiveDuration": {
  #|        "nonPositiveDuration": {
  #|          "millis": "0"
  #|        }
  #|      },
  #|      "minExceedsMaxConnections": {
  #|        "minExceedsMaxConnections": {
  #|          "minConnections": 5,
  #|          "maxConnections": 2
  #|        }
  #|      }
  #|    },
  #|    "connectionConfigErrors": {
  #|      "emptyField": {
  #|        "emptyField": {
  #|          "field": {
  #|            "host": {}
  #|          },
  #|          "input": ""
  #|        }
  #|      },
  #|      "invalidPort": {
  #|        "invalidPort": {
  #|          "port": 70000
  #|        }
  #|      }
  #|    },
  #|    "snapshotErrors": {
  #|      "zeroXid": {
  #|        "zeroXid": {}
  #|      },
  #|      "xminExceedsXmax": {
  #|        "xminExceedsXmax": {
  #|          "xmin": "10",
  #|          "xmax": "5"
  #|        }
  #|      }
  #|    },
  #|    "sqlStateErrors": {
  #|      "invalidLength": {
  #|        "invalidLength": {
  #|          "input": "235",
  #|          "actualLength": 3
  #|        }
  #|      },
  #|      "invalidCharacter": {
  #|        "invalidCharacter": {
  #|          "input": "2350!",
  #|          "ch": "!"
  #|        }
  #|      }
  #|    },
  #|    "bridgeErrors": {
  #|      "invalidHandle": {
  #|        "bridgeErr": {
  #|          "code": "invalidHandle",
  #|          "reason": "handle 99 not found"
  #|        }
  #|      },
  #|      "wrongHandleKind": {
  #|        "bridgeErr": {
  #|          "code": "wrongHandleKind",
  #|          "reason": "expected PgPool, found SqliteDatabase"
  #|        }
  #|      },
  #|      "handleClosed": {
  #|        "bridgeErr": {
  #|          "code": "handleClosed",
  #|          "reason": "handle 4 is closed"
  #|        }
  #|      },
  #|      "wireMismatch": {
  #|        "bridgeErr": {
  #|          "code": "wireMismatch",
  #|          "reason": "expected wire version 1"
  #|        }
  #|      },
  #|      "sessionClosed": {
  #|        "bridgeErr": {
  #|          "code": "sessionClosed",
  #|          "reason": "session 2 is closed"
  #|        }
  #|      },
  #|      "invalidUtf8": {
  #|        "bridgeErr": {
  #|          "code": "invalidUtf8",
  #|          "reason": "invalid UTF-8 sequence"
  #|        }
  #|      },
  #|      "internal": {
  #|        "bridgeErr": {
  #|          "code": "internal",
  #|          "reason": "unexpected failure"
  #|        }
  #|      }
  #|    }
  #|  }
  #|}
