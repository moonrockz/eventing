///|
async fn open_memory_pool(
  count : Int32,
  busy_timeout_ms? : Int32,
) -> Array[OpenedMemoryDb] {
  let pool : Array[OpenedMemoryDb] = []
  errdefer close_memory_pool(pool)
  for i in 0..<count {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L + i.to_int64() * 10_000L),
    )
    let base_cfg = @sqlite.SqliteConfig::in_memory(clock=clock.clock())
    let cfg = match busy_timeout_ms {
      Some(ms) => base_cfg.with_busy_timeout(@sqlite.BusyTimeout(ms))
      None => base_cfg
    }
    let db = @sqlite.SqliteDatabase::open(cfg)
    pool.push(OpenedMemoryDb::{ db, clock, })
  }
  pool
}
