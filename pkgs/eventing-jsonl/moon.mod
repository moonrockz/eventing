name = "moonrockz/eventing-jsonl"

version = "0.3.0"

preferred_target = "native"

import {
  "moonrockz/eventing@0.3.0",
  "moonbitlang/async@0.22.11",
}

description = "Append-only JSONL EventStore, CheckpointStore, and SnapshotStore adapter for moonrockz/eventing with a four-target pure engine and native+wasm+js OS runtime"

repository = "https://github.com/moonrockz/eventing"

license = "Apache-2.0"

keywords = [
  "event-sourcing",
  "event-store",
  "jsonl",
  "ndjson",
  "cqrs",
  "projections",
]

readme = "README.mbt.md"
