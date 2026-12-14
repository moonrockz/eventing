///|
async fn observe_rejection(
  journal : @git.Journal,
  trusted : @git.Revision,
) -> Unit {
  let rejected = try {
    ignore(journal.sync())
    false
  } catch {
    @git.GitError::InvalidObject(_)
    | @git.GitError::HistoryReplaced
    | @journal.JournalError::InvalidRecord(_)
    | @journal.JournalError::Diverged => true
    err => raise err
  }
  @expect.expect(rejected).to_be_true()
  let previous = journal.published()
  @expect.expect(previous.commit_id()).to_equal(trusted.commit_id())
  @expect.expect(previous.scan().0).to_equal(trusted.scan().0)
}

///|
async test "a symlink, unknown format, unexpected path or broken batch cannot replace the verified revision" {
  with_clones(c => {
    let first = proposal("A", "old")
    ignore(c.west.append(first))
    let trusted = c.west.sync().revision
    ignore(git(c.root, ["clone", "--branch", "events", "origin.git", "editor"]))
    let editor = c.root + "/editor"
    let blob = git(editor, ["rev-parse", "HEAD:manifest.json"])
    let name = @journal.file_name(first.stream)
    let original = @fs.read_file(editor + "/manifest.json").text()
    for change in ["link", "format", "path", "payload"] {
      ignore(git(editor, ["read-tree", trusted.commit_id().unwrap()]))
      match change {
        "link" =>
          ignore(
            git(editor, [
              "update-index",
              "--add",
              "--cacheinfo",
              "120000," + blob + ",link",
            ]),
          )
        "path" => {
          ignore(git(editor, ["update-index", "--force-remove", name]))
          ignore(
            git(editor, [
              "update-index",
              "--add",
              "--cacheinfo",
              "100644," + blob + ",unlisted.json",
            ]),
          )
        }
        "format" => {
          @fs.write_file(
            editor + "/manifest.json",
            original.replace(old="\"format\":1", new="\"format\":2"),
            create_mode=CreateOrTruncate,
          )
          ignore(git(editor, ["add", "manifest.json"]))
        }
        _ => {
          @fs.write_file(
            editor + "/" + name,
            b"{",
            create_mode=CreateOrTruncate,
          )
          ignore(git(editor, ["add", name]))
        }
      }
      ignore(git(editor, ["commit", "-m", change]))
      ignore(git(editor, ["push", "origin", "events"]))
      observe_rejection(c.west, trusted)
    }
  })
}

///|
async test "a rewritten root with the same tree is a different lineage" {
  with_clones(c => {
    ignore(c.west.append(proposal("A", "west")))
    let trusted = c.west.sync().revision
    let remote = c.root + "/origin.git"
    let tree = git(remote, ["rev-parse", "events^{tree}"])
    let other = git(remote, ["commit-tree", tree, "-m", "Different journal"])
    ignore(git(remote, ["update-ref", "refs/heads/events", other]))
    observe_rejection(c.west, trusted)
    ignore(git(remote, ["update-ref", "-d", "refs/heads/events"]))
    observe_rejection(c.west, trusted)
  })
}

///|
async test "a same-size replacement in a descendant cannot advance a cursor" {
  with_clones(c => {
    ignore(c.west.append(proposal("A", "west")))
    let trusted = c.west.sync().revision
    let remote = c.root + "/origin.git"
    ignore(git(remote, ["update-ref", "-d", "refs/heads/events"]))
    ignore(c.east.append(proposal("A", "east")))
    let changed = c.east.sync().revision
    let tree = git(remote, ["rev-parse", "events^{tree}"])
    let other = git(remote, [
      "commit-tree",
      tree,
      "-p",
      trusted.commit_id().unwrap(),
      "-m",
      "Replace contents",
    ])
    ignore(git(remote, ["update-ref", "refs/heads/events", other]))
    observe_rejection(c.west, trusted)
    let diverged = try {
      ignore(changed.scan(after=trusted.history.cursor()))
      false
    } catch {
      Diverged => true
      err => raise err
    }
    @expect.expect(diverged).to_be_true()
  })
}

///|
async test "an interrupted local ref transaction leaves only the previous complete queue" {
  with_clones(c => {
    let accepted = proposal("A", "first")
    let next = proposal("B", "second")
    ignore(c.west.append(accepted))
    let refs = git(c.root + "/west", [
      "for-each-ref", "--format=%(refname)", "refs/eventing/journals",
    ])
    let lock = c.root + "/west/.git/" + refs + ".lock"
    @fs.write_file(lock, b"external")
    let interrupted = try {
      ignore(c.west.append(next))
      false
    } catch {
      @git.GitError::CommandFailed("update-ref", _) => true
      err => raise err
    }
    @expect.expect(interrupted).to_be_true()
    @expect.expect(c.west.pending()).to_equal([accepted])
    @fs.remove(lock)
    @expect.expect(c.west.append(next)).to_equal(Queued(next))
    @expect.expect(c.west.pending()).to_equal([accepted, next])
  })
}
