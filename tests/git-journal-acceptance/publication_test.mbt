///|
/// Strip hook `GIT_*` variables so pre-push (and similar) does not redirect
/// these commands into the product worktree via an inherited `GIT_DIR`.
fn test_git_environment() -> Map[String, String] {
  let env = @env.get_env_vars()
  for key in env.keys().collect() {
    if key.to_upper().has_prefix("GIT_") {
      env.remove(key)
    }
  }
  env["GIT_AUTHOR_NAME"] = "Eventing Test"
  env["GIT_AUTHOR_EMAIL"] = "test@localhost"
  env["GIT_COMMITTER_NAME"] = "Eventing Test"
  env["GIT_COMMITTER_EMAIL"] = "test@localhost"
  env["GIT_TERMINAL_PROMPT"] = "0"
  env
}

///|
async fn git(dir : String, args : Array[String]) -> String {
  let (code, out, err) = @process.collect_output(
    "git",
    [
      "-c", "user.name=Eventing Test", "-c", "user.email=test@localhost", "-c", "commit.gpgSign=false",
      "-c", "core.hooksPath=/dev/null", ..args,
    ],
    cwd=dir,
    inherit_env=false,
    extra_env=test_git_environment(),
  )
  guard code == 0 else { fail("git \{args[0]} failed: \{err.text()}") }
  out.text().trim_end(chars="\r\n").to_owned()
}

///|
priv struct Clones {
  root : String
  west : @git.Journal
  east : @git.Journal
}

///|
async fn remove_tree(root : String) -> Unit nocancel {
  @async.protect_from_cancel(() => {
    @fs.rmdir(root, recursive=true) catch {
      _ =>
        if @env.get_env_var("OS") == Some("Windows_NT") {
          let pattern = root.replace_all(old="/", new="\\") + "\\*"
          ignore(
            @process.collect_output("attrib", [
              "-R", "-H", "-S", pattern, "/S", "/D",
            ]) catch {
              _ => (0, "", "")
            },
          )
          for attempt in 0..<5 {
            try {
              @fs.rmdir(root, recursive=true)
              return
            } catch {
              err => if attempt == 4 { raise err } else { @async.sleep(50) }
            }
          }
        } else {
          ignore(
            @process.collect_output("chmod", ["-R", "u+rwX", root]) catch {
              _ => (0, "", "")
            },
          )
          @fs.rmdir(root, recursive=true)
        }
    }
  }) catch {
    _ => ()
  }
}

///|
async fn[T] with_clones_on(
  branch : @git.Branch,
  run : async (Clones) -> T,
) -> T {
  let root = @fs.tmpdir(prefix="eventing-journal")
  defer remove_tree(root)
  ignore(git(root, ["init", "--bare", "-b", "main", "origin.git"]))
  ignore(git(root, ["clone", "origin.git", "west"]))
  let west = root + "/west"
  ignore(git(west, ["commit", "--allow-empty", "-m", "Product root"]))
  ignore(git(west, ["push", "origin", "main"]))
  ignore(git(root, ["clone", "origin.git", "east"]))
  run({
    root,
    west: @git.Journal(west, branch),
    east: @git.Journal(root + "/east", branch),
  })
}

///|
async fn[T] with_clones(run : async (Clones) -> T) -> T {
  with_clones_on(@git.Branch("events"), run)
}

///|
fn proposal(
  stream : String,
  name : String,
  base~ : @journal.Prefix = @journal.Prefix::empty(),
) -> @journal.Batch raise {
  @journal.Batch(@journal.BatchId(name), @eventing.StreamId(stream), base, [
    @journal.Event(@eventing.EventId(name + "-1"), b"first"),
    @journal.Event(@eventing.EventId(name + "-2"), b"\x00\xff\x10"),
  ])
}

///|
priv struct Product {
  head : String
  index : Bytes
  files : String
  text : String
}

///|
async fn product(dir : String) -> Product {
  {
    head: git(dir, ["rev-parse", "HEAD"]),
    index: @fs.read_file(dir + "/.git/index").binary(),
    files: git(dir, ["ls-files", "-s"]),
    text: @fs.read_file(dir + "/product.txt").text(),
  }
}

///|
priv struct PublicationWorld {
  before : Product
  after : Product
  expected : @journal.Batch
  observed : ReadOnlyArray[@journal.Entry]
  pending : ReadOnlyArray[@journal.Batch]
  receipt : @git.Receipt
}

///|
impl @moonspec.World for PublicationWorld with fn configure(self, setup) {
  setup.given0("a clone with staged and unstaged product edits", () => {
    @expect.expect(self.before.files.contains("product.txt")).to_be_true()
    @expect.expect(self.before.text).to_equal("working")
  })
  setup.when0(
    "the other clone loses the acknowledgment of a two event publication",
    () => @expect.expect(self.pending).to_equal([self.expected]),
  )
  setup.then0(
    "a retry finds one original batch without changing product state",
    () => {
      @expect.expect(self.observed.length()).to_equal(1)
      let entry = self.observed[0]
      @expect.expect_all(s => {
        s.expect(entry.batch).to_equal(self.expected)
        s.expect(entry.tail.version).to_equal(Some(@eventing.StreamVersion(2L)))
        s.expect(self.receipt).to_equal(Published(entry))
        s.expect(self.after.head).to_equal(self.before.head)
        s.expect(self.after.index).to_equal(self.before.index)
        s.expect(self.after.files).to_equal(self.before.files)
        s.expect(self.after.text).to_equal(self.before.text)
      })
    },
  )
}

///|
async test "publish two events and recover a lost acknowledgment" {
  let trace = with_clones(c => {
    let dir = c.root + "/east"
    @fs.write_file(dir + "/product.txt", b"staged")
    ignore(git(dir, ["add", "product.txt"]))
    @fs.write_file(
      dir + "/product.txt",
      b"working",
      create_mode=CreateOrTruncate,
    )
    let before = product(dir)
    let expected = proposal("team/../A", "west")
    @expect.expect(c.west.append(expected)).to_equal(Queued(expected))
    @expect.expect(c.west.append(expected)).to_equal(Queued(expected))
    @expect.expect(c.west.preview(expected.stream).length()).to_equal(1)
    @expect.expect(c.west.published().history.streams().length()).to_equal(0)
    let publication = c.west.prepare()
    @expect.expect(publication.push() is Sent).to_be_true()
    let pending = c.west.pending()
    let first = c.east.sync()
    let after = product(dir)
    let observed = first.revision.history.read(expected.stream)
    let retry = c.west.sync()
    @expect.expect(retry.revision.commit_id()).to_equal(
      first.revision.commit_id(),
    )
    @expect.expect(retry.pending.is_empty()).to_be_true()
    let receipt = c.west.append(expected)
    PublicationWorld::{ before, after, expected, observed, pending, receipt, }
  })
  let feature =
    #|Feature: Isolated journal publication
    #|  Scenario: The first response is lost
    #|    Given a clone with staged and unstaged product edits
    #|    When the other clone loses the acknowledgment of a two event publication
    #|    Then a retry finds one original batch without changing product state
  @moonspec.run_or_fail_sync(
    () => trace,
    @moonspec.RunOptions::RunOptions([Text("journal.feature", feature)]),
  )
}

///|
async test "the archive record is bound to a published prefix and survives a later append" {
  with_clones(c => {
    let batch = proposal("A", "a1")
    ignore(c.west.append(batch))
    let base = c.west.sync().revision
    guard base.commit_id() is Some(locator) else { fail("no publication") }
    let version = @eventing.StreamVersion(2L)
    let entries = base.history.archive_entries(batch.stream, version)
    let archive = @archives.seal(
      source=@archives.Source(identity="events", locator~),
      stream=batch.stream,
      entries~,
      schema=@eventing.SchemaVersion(1),
      summary=b"two",
    )
    ignore(c.west.sync(archives=[archive]))
    ignore(c.east.sync())
    ignore(
      c.east.append(proposal("A", "a2", base=base.history.tail(batch.stream))),
    )
    let latest = c.east.sync().revision
    @expect.expect(latest.archives).to_equal([archive])
    @expect.expect(latest.archives[0].restore(Some(entries)).detail()).to_equal(
      entries,
    )
    @expect.expect(latest.scan(after=base.history.cursor()).0.length()).to_equal(
      1,
    )
  })
}

///|
async test "a leading-underscore orphan branch publishes and synchronizes end to end" {
  with_clones_on(@git.Branch("__mission-control__"), c => {
    let remote = c.root + "/origin.git"
    let west_dir = c.root + "/west"
    let main_head = git(west_dir, ["rev-parse", "HEAD"])
    @expect.expect(
      git(west_dir, ["check-ref-format", "--branch", "__mission-control__"]),
    ).to_equal("__mission-control__")
    let first = proposal("mission/run-1", "mc-1")
    @expect.expect(c.west.append(first)).to_equal(Queued(first))
    let published = c.west.sync()
    @expect.expect(published.outcome is Confirmed).to_be_true()
    @expect.expect(published.pending.is_empty()).to_be_true()
    guard published.revision.commit_id() is Some(root_commit) else {
      fail("missing initial commit on __mission-control__")
    }
    let remote_tip = git(remote, [
      "rev-parse", "--verify", "refs/heads/__mission-control__",
    ])
    let parents = git(remote, ["rev-list", "--parents", "-n", "1", remote_tip])
    let synced = c.east.sync()
    let observed = synced.revision.history.read(first.stream)
    @expect.expect(observed.length()).to_equal(1)
    let second = proposal(
      "mission/run-1",
      "mc-2",
      base=synced.revision.history.tail(first.stream),
    )
    @expect.expect(c.east.append(second)).to_equal(Queued(second))
    let updated = c.east.sync()
    @expect.expect(updated.outcome is Confirmed).to_be_true()
    let readback = c.west.sync()
    let entries = readback.revision.history.read(first.stream)
    @expect.expect(entries.length()).to_equal(2)
    let head_after = git(west_dir, ["rev-parse", "HEAD"])
    @expect.expect_all(s => {
      s.expect(remote_tip).to_equal(root_commit)
      s.expect(parents).to_equal(root_commit)
      s.expect(head_after).to_equal(main_head)
      s.expect(synced.revision.commit_id()).to_equal(Some(root_commit))
      s.expect(observed[0].batch).to_equal(first)
      s.expect(entries.map(e => e.batch)).to_equal([first, second])
      s
      .expect(entries[1].tail.version)
      .to_equal(Some(@eventing.StreamVersion(4L)))
    })
  })
}
