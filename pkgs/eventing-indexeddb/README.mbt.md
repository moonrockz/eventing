# moonrockz/eventing-indexeddb

Browser and Web Platform IndexedDB `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter for
`moonrockz/eventing`, with sequential declarative transactional inline projections and optional
same-tab plus cross-tab `BroadcastChannel` notifications.

- **`moonrockz/eventing-indexeddb/core`:** Pure four-target (`wasm`, `wasm-gc`, `js`, `native`)
  configuration smart constructors (`IndexedDbName`, `ObjectStoreName`, `IndexedDbSchemaVersion`,
  `BroadcastChannelName`, `IdbDurability`, `IndexedDbConfig`), lossless 8-byte big-endian `Int64`
  key codec, externally tagged record DTOs, pure synchronous `IdbTxStep` transaction state machine,
  `IdbBackend` port, and `InMemoryIdbBackend`.
- **`moonrockz/eventing-indexeddb` (root):** `js`-target browser runtime (`supported_targets = "js"`,
  `preferred_target = "js"`) with zero Node.js or C dependencies. Executes every transaction as one
  synchronous `IDBRequest.onsuccess` callback chain so IndexedDB never auto-commits mid-append,
  enforces pre-mutation `schema_format_version` guards inside `onupgradeneeded`, and supports
  `BroadcastChannel` commit wakeups.

## Example

```mbt check
///|
async fn open_and_append_example(
  clock : @eventing.Clock,
) -> @eventing.AppendResult {
  let balances = @indexeddb.ObjectStoreName("account_balances")
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("app-ledger"),
    clock~,
    projection_stores=[@indexeddb.ProjectionStoreSpec(balances)],
    broadcast_channel=Some(@indexeddb.BroadcastChannelName("app-ledger-sync")),
  )
  let store = @indexeddb.IndexedDbStore::open(config)
  defer store.close()
  let store = store.with_inline_projection(
    @indexeddb.IndexedDbInlineProjectionFn(project=(events, _) => {
      let sid = events[0].stream_id().as_string()
      [
        @indexeddb.IdbProjectionOp::Put(
          store=balances,
          key=sid,
          value=@indexeddb.IdbProjectionValue::Json(
            Json::number(events.length().to_double()),
          ),
        ),
      ]
    }),
  )
  store
  .event_store()
  .append(
    @eventing.StreamId("account-42"),
    NoStream,
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("evt-1"),
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "balance": 100.0 }),
      ),
    ],
    stream_type=Some(@eventing.StreamType("account")),
  )
}

///|
test "configure IndexedDB store and verify smart constructors" {
  ignore(open_and_append_example)
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let balances = @indexeddb.ObjectStoreName("account_balances")
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("app-ledger"),
    clock=clock.clock(),
    projection_stores=[@indexeddb.ProjectionStoreSpec(balances)],
  )
  assert_eq(config.durability(), @indexeddb.IdbDurability::Strict)
  assert_true(config.has_projection_store(balances))
}
```
