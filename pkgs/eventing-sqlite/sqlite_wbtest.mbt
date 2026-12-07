///|
async test "open initializes PRAGMA foreign_keys and PRAGMA busy_timeout" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let timeout = BusyTimeout(2500)
  let db = SqliteDatabase::open(
    SqliteConfig::in_memory(clock=clock.clock()).with_busy_timeout(timeout),
  )
  defer db.close()
  let fk_rows = db.driver.query("PRAGMA foreign_keys", [])
  assert_eq(fk_rows.length(), 1)
  assert_eq(fk_rows[0].int(0), 1)
  let bt_rows = db.driver.query("PRAGMA busy_timeout", [])
  assert_eq(bt_rows.length(), 1)
  assert_eq(bt_rows[0].int(0), 2500)
  // Exercise one async EventStore call so this shared async test stays warning-free on native.
  let store : &@eventing.EventStore = db.event_store()
  assert_eq(store.stream_version(@eventing.StreamId("missing")), None)
}
