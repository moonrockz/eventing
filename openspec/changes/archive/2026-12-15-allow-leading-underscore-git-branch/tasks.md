# Tasks

## 1. Expand `Branch` smart constructor and verify end to end

Bead: eventing-8e3.1

- [x] 1.1 Update `Branch::Branch` and its doc comment in `pkgs/eventing-git/git.mbt` and documentation in `pkgs/eventing-git/README.mbt.md` to allow leading underscores while requiring at least one ASCII letter or digit.
- [x] 1.2 Expand whitebox boundary tests in `pkgs/eventing-git/git_wbtest.mbt` and add an end-to-end two-clone acceptance test for `__mission-control__` in `tests/git-journal-acceptance/publication_test.mbt`.
- [x] 1.3 Validate OpenSpec artifacts (`mise run openspec:validate`), run the full `Strict` verification suite (`mise run format`, `mise run check`, `mise run test:scripts`), and archive this change on landing.
