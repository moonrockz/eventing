///|
async test "CliGitBackend passes all shared GitBackend conformance checks on server targets" {
  let harness = @conformance.GitJournalHarness(create_fixture=branch => {
    let root = make_temp_dir("eventing-git-conf")
    ignore(git(root, ["init", "--bare", "-b", "main", "origin.git"]))
    ignore(git(root, ["clone", "origin.git", "west"]))
    let west = root + "/west"
    ignore(git(west, ["commit", "--allow-empty", "-m", "Product root"]))
    ignore(git(west, ["push", "origin", "main"]))
    ignore(git(root, ["clone", "origin.git", "east"]))
    ignore(git(west, ["worktree", "add", "--detach", "../linked", "HEAD"]))
    @conformance.GitJournalFixture(
      branch~,
      west=@git.Journal(west, branch).as_core(),
      east=@git.Journal(root + "/east", branch).as_core(),
      linked=@git.Journal(root + "/linked", branch).as_core(),
      cleanup=() => remove_tree(root),
    )
  })
  @conformance.run_all_conformance_checks(harness)
}
