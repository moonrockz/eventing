# Release troubleshooting

## Version mismatch

Run `mise run validate:versions`. On the release branch, run
`moonx scripts/toolchain.mbtx scripts/versions.mbtx set X.Y.Z` and inspect the diff. Do not alter
third-party dependency pins.

## Missing notes or unfinished highlights

The Release workflow refuses a missing `## [X.Y.Z]` section or an unreplaced
`<!-- Highlights: ... -->` marker in `CHANGELOG.md`. Fix `CHANGELOG.md` in a reviewed PR, merge it
into `main`, and dispatch `release.yml` again.

## Registry authentication failure

Verify that `MOONCAKES_USER_TOKEN` is available to `moonrockz/eventing`. `mise run release:credentials`
writes credentials using `MOON_HOME` when set (or `~/.moon/credentials.json`). Never print tokens
or commit credentials.

## Partial publication

Run `gh run rerun <run-id> --failed` after a transient network error. Already-published module
versions count as complete in `scripts/publish.mbtx`. For a permanent code defect, prepare a new
version; mooncakes.io versions cannot be overwritten.

## Publication succeeded but GitHub release failed

Rerun failed jobs on the same workflow run to preserve the validated source commit and version.
`scripts/release.mbtx github` is idempotent and refuses to move an existing tag to a different
commit.
