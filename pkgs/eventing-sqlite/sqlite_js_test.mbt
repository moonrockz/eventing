///|
async test "js target rejects SqliteStorage::File with UnsupportedTargetStorage" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let path = @sqlite.SqliteFilePath("bank.sqlite")

  let wal_err : @sqlite.SqliteOpenError? = try {
    ignore(
      @sqlite.SqliteDatabase::open(
        @sqlite.SqliteConfig::file(path, clock=clock.clock()),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  match wal_err {
    Some(UnsupportedTargetStorage(target~, reason~)) => {
      assert_eq(target, "js")
      assert_true(!reason.is_empty())
    }
    _ =>
      fail("expected UnsupportedTargetStorage on js target for WAL file config")
  }

  let del_err : @sqlite.SqliteOpenError? = try {
    ignore(
      @sqlite.SqliteDatabase::open(
        @sqlite.SqliteConfig::file(
          path,
          clock=clock.clock(),
          journal_mode=Delete,
        ),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  match del_err {
    Some(UnsupportedTargetStorage(target~, reason~)) => {
      assert_eq(target, "js")
      assert_true(!reason.is_empty())
    }
    _ =>
      fail(
        "expected UnsupportedTargetStorage on js target for DELETE file config",
      )
  }
}
