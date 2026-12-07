///|
priv struct JsStorageGuardWorld {
  mut file_path : @sqlite.SqliteFilePath?
  mut wal_err : @sqlite.SqliteOpenError?
  mut del_err : @sqlite.SqliteOpenError?
}

///|
fn JsStorageGuardWorld::create() -> JsStorageGuardWorld {
  JsStorageGuardWorld::{ file_path: None, wal_err: None, del_err: None, }
}

///|
impl @moonspec.World for JsStorageGuardWorld with fn configure(self, setup) {
  setup.given1("a validated SQLite file path {string} on the js target", fn(
    raw_path : String,
  ) raise {
    self.file_path = Some(@sqlite.SqliteFilePath(raw_path))
  })
  setup.when0(
    "I attempt to open file-backed SQLite databases in WAL and DELETE journal modes",
    () => {
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
      let path = self.file_path.unwrap()
      self.wal_err = try {
        @testing.run_async_now(() => {
          let db = @sqlite.SqliteDatabase::open(
            @sqlite.SqliteConfig::file(path, clock=clock.clock()),
          )
          db.close()
        })
        None
      } catch {
        @sqlite.SqliteOpenError::UnsupportedTargetStorage(..) as err =>
          Some(err)
        err => fail("unexpected error: \{err}")
      }
      self.del_err = try {
        @testing.run_async_now(() => {
          let db = @sqlite.SqliteDatabase::open(
            @sqlite.SqliteConfig::file(
              path,
              clock=clock.clock(),
              journal_mode=Delete,
            ),
          )
          db.close()
        })
        None
      } catch {
        @sqlite.SqliteOpenError::UnsupportedTargetStorage(..) as err =>
          Some(err)
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.then1(
    "both open attempts fail with UnsupportedTargetStorage for target {string}",
    fn(expected_target : String) raise {
      match (self.wal_err, self.del_err) {
        (
          Some(
            @sqlite.SqliteOpenError::UnsupportedTargetStorage(
              target=wal_target,
              reason=wal_reason,
            ),
          ),
          Some(
            @sqlite.SqliteOpenError::UnsupportedTargetStorage(
              target=del_target,
              reason=del_reason,
            ),
          ),
        ) =>
          @expect.expect_all(s => {
            s.expect(wal_target).to_equal(expected_target)
            s.expect(wal_reason.is_empty()).to_be_false()
            s.expect(del_target).to_equal(expected_target)
            s.expect(del_reason.is_empty()).to_be_false()
          })
        _ => fail("expected UnsupportedTargetStorage for both WAL and DELETE")
      }
    },
  )
}

///|
let sqlite_js_storage_guard_feature : String =
  #|Feature: JavaScript SQLite target storage guard
  #|
  #|  Scenario: JavaScript target rejects WAL and DELETE file-backed configurations with UnsupportedTargetStorage
  #|    Given a validated SQLite file path "bank.sqlite" on the js target
  #|    When I attempt to open file-backed SQLite databases in WAL and DELETE journal modes
  #|    Then both open attempts fail with UnsupportedTargetStorage for target "js"
  #|

///|
test "acceptance (js): file-backed SQLite configurations raise UnsupportedTargetStorage" {
  run_gherkin_feature(
    "features/sqlite_js_storage_guard.feature",
    sqlite_js_storage_guard_feature,
    JsStorageGuardWorld::create,
  )
}
