name = "moonrockz/eventing-sqlite"

version = "0.5.0"

preferred_target = "native"

import {
  "moonrockz/eventing@0.5.0",
  "moonbitstack/moondb@0.3.3",
  "moonbitstack/moonsqlite@0.4.3",
  "moonbitlang/async@0.22.11",
}

description = "Embedded SQLite EventStore, CheckpointStore, and SnapshotStore adapter for moonrockz/eventing on native and js"

repository = "https://github.com/moonrockz/eventing"

license = "Apache-2.0"

keywords = [ "event-sourcing", "event-store", "sqlite", "cqrs", "projections" ]

readme = "README.mbt.md"
