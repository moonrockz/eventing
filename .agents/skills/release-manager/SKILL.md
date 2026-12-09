---
name: release-manager
description: Prepare, validate, publish, and troubleshoot moonrockz/eventing library releases.
---

# Release manager

Read `AGENTS.md`, `CONTRIBUTING.md`, and `README.md`. This repository publishes `moonrockz/eventing`
(and public adapter modules listed in `scripts/publish.mbtx` and `scripts/release.mbtx`) to
mooncakes.io, GitHub Releases, and (when `publish_npm=true`) the lockstep `@moonrockz/*` TypeScript
packages to npm.

Version `0.0.0` is an unpublished scaffold and must never be released.

1. Verify a clean `main` branch, passing CI (`ci-ok`), and `mise run release:status`. Confirm which
   capabilities are ready for release.
2. Track the release in Beads under the appropriate epic and claim the release task.
3. Inspect `mise run release:version`, then run `mise run release:prepare -- X.Y.Z` with the
   intended version. This creates `release/vX.Y.Z` locally, updates versions across `moon.mod`,
   `sdks/ts/packages/*/package.json` (and adapter `peerDependencies`), refreshes `sdks/ts/bun.lock`,
   and prepends a `git-cliff` section to `CHANGELOG.md`.
4. Replace the `<!-- Highlights: ... -->` placeholder in `CHANGELOG.md` with concrete user-facing
   release notes. Run `mise run check`, `mise run test:scripts`, `mise run build:ts`,
   `mise run lint:ts`, `mise run test:ts`, and `mise run pack:ts`.
5. Commit `chore(release): vX.Y.Z`, push, and open a release PR once authorized by the owner. Wait
   for `ci-ok` and code review before merging.
6. After merge, dispatch `gh workflow run release.yml --ref main -f version=X.Y.Z -f dry_run=true`
   and wait for validation (including `npm-tarballs` packing and isolated install) to pass.
7. When publishing is authorized, dispatch again with `-f dry_run=false` (add `-f publish_npm=true`
   to also publish `@moonrockz/*` tarballs to npm using `NPM_TOKEN`). The workflow validates
   `main`, publishes the modules in `scripts/publish.mbtx` to mooncakes.io in dependency order,
   optionally publishes the pre-validated npm tarballs with `--access public`, and creates the
   GitHub release `vX.Y.Z`.
8. Run `mise run release:status`, verify each registry entry and the GitHub tag/release, close the
   Beads task, and sync with `bd dolt pull && bd dolt push`.

Publishing requires `MOONCAKES_USER_TOKEN` (and `NPM_TOKEN` when `publish_npm=true`) and is
permanent. Never publish `0.0.0`, publish from a workstation, delete releases, or move tags. Rerun
failed jobs after transient network failures. See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for
recovery steps.
