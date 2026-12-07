# moonrockz/eventing-sqlite

Embedded SQLite storage adapter for `moonrockz/eventing`, supporting the `native` and `js` targets
(`supported_targets = "+native+js"`).

- On `native`, `moonbitstack/moonsqlite` links its vendored SQLite amalgamation and supports both
  in-memory and file-backed WAL databases.
- On `js`, `moonbitstack/moonsqlite` loads the official `@sqlite.org/sqlite-wasm` WebAssembly build
  at runtime through the `MOONSQLITE_ENGINE` environment variable and supports in-memory databases.
- `wasm` and `wasm-gc` workspace builds exclude this package cleanly so `moonrockz/eventing` keeps
  zero external dependencies across all four targets.

## Local setup for `js` tests (`MOONSQLITE_ENGINE`)

To run `mise run test -- js` or `moon test pkgs/eventing-sqlite --target js` locally, install the
pinned `@sqlite.org/sqlite-wasm` build (`3.54.1-build1`) and export `MOONSQLITE_ENGINE` pointing to
its `dist` directory (which contains `node.mjs` and `sqlite3.wasm`):

```shell
engine_root="${HOME}/.cache/eventing/sqlite-wasm/3.54.1-build1"
mkdir -p "${engine_root}"
npm install --prefix "${engine_root}" --no-save --no-audit --no-fund \
  @sqlite.org/sqlite-wasm@3.54.1-build1
export MOONSQLITE_ENGINE="${engine_root}/node_modules/@sqlite.org/sqlite-wasm/dist"
mise run test -- js
```

## Append and read example

```mbt check
///|
async test "append and read events through SqliteEventStore" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store : &@eventing.EventStore = db.event_store()
  let stream = @eventing.StreamId("account-42")
  let result = store.append(
    stream,
    NoStream,
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("evt-1"),
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "balance": 100 }),
      ),
    ],
    stream_type=Some(@eventing.StreamType("account")),
  )
  assert_eq(result.recorded_events().length(), 1)
  let events = store.read_stream(stream, options=@eventing.ReadStreamOptions())
  assert_eq(events.length(), 1)
  assert_eq(events[0].event_id(), @eventing.EventId("evt-1"))
}
```

## DeciderRunner with inline projections, snapshots, and checkpoints

```mbt check
///|
priv enum BankCmd {
  Open(Int32)
  Deposit(Int32)
}

///|
priv enum BankEvt {
  Opened(Int32)
  Deposited(Int32)
}

///|
#derive(Eq, Debug)
priv enum BankState {
  Unopened
  Open(Int32)
}

///|
#derive(Eq, Debug)
priv enum BankReject {
  AlreadyOpen
  NotOpen
}

///|
async test "DeciderRunner with SQLite inline projection, snapshots, and catch-up checkpoints" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(100_000L))
  let ids = @testing.SequentialIdGenerator(prefix="bank-evt")
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()

  // Create a caller-owned SQLite read-model table through the serialized database helper.
  ignore(
    db.execute(
      "CREATE TABLE account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
      [],
    ),
  )

  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_t = @eventing.EventType("account.deposited.v1")
  let codec : @eventing.EventCodec[BankEvt] = @eventing.EventCodec(
    encode=evt => {
      match evt {
        Opened(amount) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
            payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
          )
        Deposited(amount) =>
          @eventing.EncodedEvent(
            event_type=deposited_t,
            payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
          )
      }
    },
    decode=(event_type, payload) => {
      let amount = match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match fields.get("amount") {
            Some(Number(n, ..)) => n.to_int()
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type~,
                reason="missing amount",
              )
          }
        _ =>
          raise @eventing.CodecError::MalformedPayload(
            event_type~,
            reason="expected JSON object",
          )
      }
      if event_type == opened_t {
        Opened(amount)
      } else if event_type == deposited_t {
        Deposited(amount)
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )

  let decider : @eventing.Decider[BankCmd, BankState, BankEvt, BankReject] = @eventing.Decider(
    initial=BankState::Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(amount), Unopened) => Ok([Opened(amount)])
        (Open(_), Open(_)) => Err(AlreadyOpen)
        (Deposit(amount), Open(_)) => Ok([Deposited(amount)])
        (Deposit(_), Unopened) => Err(NotOpen)
      }
    },
    evolve=(state, evt) => {
      match (state, evt) {
        (_, Opened(amount)) => Open(amount)
        (Open(bal), Deposited(amount)) => Open(bal + amount)
        (Unopened, Deposited(amount)) => Open(amount)
      }
    },
  )

  // Register a transactional inline projection hook that updates account_balances inside append.
  let balance_projection = @sqlite.inline_projection((tx, events) => {
    for raw in events {
      let decoded = codec.decode_stored(raw) catch {
        err => raise @eventing.EventStoreError::CodecError(err)
      }
      let delta : Int64 = match decoded.data() {
        Opened(amount) => amount.to_int64()
        Deposited(amount) => amount.to_int64()
      }
      ignore(
        tx.execute(
          "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?) ON CONFLICT(stream_id) DO UPDATE SET balance = account_balances.balance + excluded.balance",
          [
            @moondb.Value::Text(raw.stream_id().as_string()),
            @moondb.Value::Int64(delta),
          ],
        ),
      )
    }
  })

  let store = db.event_store(inline_projections=[balance_projection])
  let checkpoints = db.checkpoint_store()
  let snapshots = db.snapshot_store()

  let snapshot_codec : @eventing.SnapshotCodec[BankState] = @eventing.SnapshotCodec(
    encode=state => {
      match state {
        Unopened => @eventing.Payload::Json({ "open": false })
        Open(bal) =>
          @eventing.Payload::Json({ "open": true, "balance": bal.to_double() })
      }
    },
    decode=payload => {
      match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match (fields.get("open"), fields.get("balance")) {
            (Some(True), Some(Number(n, ..))) => Open(n.to_int())
            (Some(False), _) => Unopened
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type=opened_t,
                reason="invalid snapshot state",
              )
          }
        _ =>
          raise @eventing.CodecError::MalformedPayload(
            event_type=opened_t,
            reason="expected JSON snapshot",
          )
      }
    },
  )

  let runner = @eventing.DeciderRunner(
    store~,
    decider~,
    codec~,
    id_generator=ids.id_generator(),
    stream_type=@eventing.StreamType("account"),
    snapshots=@eventing.SnapshotConfig(
      store=snapshots,
      codec=snapshot_codec,
      clock=clock.clock(),
      policy=@eventing.SnapshotPolicy::every(2),
    ),
  )

  let stream = @eventing.StreamId("account-42")
  ignore(runner.execute(stream, Open(100)))
  let outcome = runner.execute(stream, Deposit(50))
  assert_eq(outcome.state(), Some(BankState::Open(150)))
  assert_eq(
    runner.execute(stream, Open(10)).rejection(),
    Some(BankReject::AlreadyOpen),
  )

  // Inline projection committed atomically with the appended events.
  let row = db
    .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-42"),
    ])
    .unwrap()
  assert_eq(row.int64(0), 150L)

  // SnapshotPolicy::every(2) persisted a snapshot at version 2.
  let saved_snap = @eventing.SnapshotStore::load(snapshots, stream).unwrap()
  assert_eq(saved_snap.stream_version(), @eventing.StreamVersion(2L))

  // CatchUpRunner advances SqliteCheckpointStore across committed account events.
  let mut seen = 0
  let catch_up = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=@eventing.ProjectionName("account-audit"),
    batch_size=@eventing.BatchSize(10),
    codec~,
    stream_type=@eventing.StreamType("account"),
    handler=@eventing.ProjectionHandler(batch => seen += batch.length()),
  )
  let summary = catch_up.catch_up_all()
  assert_eq(summary.events_processed(), 2)
  assert_eq(seen, 2)
  assert_eq(
    @eventing.CheckpointStore::load(
      checkpoints,
      @eventing.ProjectionName("account-audit"),
    ),
    summary.last_position(),
  )
}
```
