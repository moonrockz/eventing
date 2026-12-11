# Contributing to Eventing for MoonBit

Read [README.md](README.md) first to set up the toolchain. This guide explains how to plan a change
with OpenSpec, track work in Beads, land a pull request, and prepare a release.

## How work moves

1. Write or update an OpenSpec change under `openspec/changes/`. It holds the proposal,
   `design.md`, EARS requirements, and `tasks.md`.
2. Track implementation work in Beads (`bd`). Each task group in `tasks.md` has one bead under an
   owning epic for the change.
3. Claim one bead at a time, implement it following [CODING_STANDARDS.md](CODING_STANDARDS.md),
   verify in `Strict` mode ([test-director](.agents/skills/test-director/SKILL.md)), and review
   against [code-review](.agents/skills/code-review/SKILL.md).
4. Tick completed tasks in `tasks.md`, pass CI (`ci-ok`), and merge the pull request. The pull
   request that lands the last task group archives the OpenSpec change.
5. After merge, close the beads with the PR number and merge SHA, and sync Beads. See
   [Land a change](#land-a-change).

A typo fix, dependency bump, or build-only adjustment does not need an OpenSpec change. Any change
to public behavior, public APIs, module boundaries, or requirements needs one.

## OpenSpec (`moonrockz-design`)

[OpenSpec](https://github.com/Fission-AI/OpenSpec) is pinned in `.config/mise/config.toml`. Run it
through mise:

```shell
mise exec -- openspec list                  # changes in progress
mise exec -- openspec list --specs          # accepted specifications
mise exec -- openspec show <change>         # inspect one change
mise run openspec:validate                  # strict schema + spec + change validation
mise run openspec:setup                     # validate schema and regenerate agent skills
```

This repository uses the `moonrockz-design` schema in `openspec/schemas/moonrockz-design/`, which
writes designs in Markdown (`design.md`, NOT `design.html`).

| Path | Contents |
| --- | --- |
| `openspec/config.yaml` | Project context and rules for every change |
| `openspec/schemas/moonrockz-design/` | Committed `moonrockz-design` schema and templates |
| `openspec/specs/<capability>/spec.md` | Accepted requirements, one folder per capability |
| `openspec/changes/<change>/` | Active change proposal (`proposal.md`, `design.md`, `specs/`, `tasks.md`) |
| `openspec/changes/archive/` | Archived completed changes |

### Writing a change

Use kebab-case names starting with a verb (for example `add-decider-core` or
`add-inmemory-event-store`). Use the OpenSpec skills (`openspec-explore`, `openspec-propose`,
`openspec-update-change`, `openspec-apply-change`, `openspec-sync-specs`,
`openspec-archive-change`) or run `mise exec -- openspec new change <name>`.

Rules for every artifact:

- Write in ASD-STE100 Simplified Technical English.
- Write requirements in EARS form with uppercase `SHALL` and testable `#### Scenario:` blocks.
- Label design decisions in `design.md` as `Owner` (maintainer decision) or `Call` (author call).
- State explicitly what is out of scope and confirm whether zero external dependencies on
  `moonrockz/eventing` is preserved.
- Make the first task group a tracer bullet through the slice.
- Validate with `mise run openspec:validate` before requesting review.

## Tracking work in Beads (`bd`)

Database `eventing` syncs with `git+https://github.com/moonrockz/eventing.git` (`refs/dolt/data`).

```shell
bd bootstrap                 # hydrate on a fresh clone
bd ready                     # list unblocked beads
bd show <id>                 # inspect one bead and its dependencies
bd update <id> --claim       # claim before starting work
bd close <id> --reason "..." # close after the PR merges
bd dolt pull && bd dolt push # sync tracker state
```

After a change is approved, create an owning epic and one child bead for each numbered task group in
`tasks.md`. Record each bead ID on the group's `Bead:` line and add dependencies where one group
depends on another.

## Land a change

1. Verify in `Strict` mode (`mise run check`, `mise run test:scripts`, for TypeScript/bridge changes `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, `mise run pack:ts`, and for Scala/native-bridge changes `mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, `mise run pack:scala`) and run a code review
   using `.agents/skills/code-review/SKILL.md`.
2. Ensure all `pkg.generated.mbti` files are up to date and staged, and `mise run format` has been
   run.
3. Tick the completed tasks in `tasks.md`. If this PR lands the final task group of an OpenSpec
   change, archive the change with `openspec-archive-change` in the same PR.
4. Open a pull request and wait for `ci-ok` to pass.
5. After the PR merges into `main`:
   - Close the landed beads with `bd close <id> --reason "Landed in #<pr> (<sha>)"`.
   - Close the owning epic only when every child bead is closed.
   - Run `bd dolt pull && bd dolt push` and verify the push succeeds.
   - Delete the merged branch.

Do not close a bead before its PR merges.

## Commits and pull requests

- Use [Conventional Commits](https://www.conventionalcommits.org/), for example
  `feat(core): add Decider and View types` or `docs(openspec): propose add-decider-core`.
- Do not add AI attribution lines or `Co-Authored-By` trailers to commits, PRs, or issues.
- Install git hooks with `mise run hooks:install`. Pre-commit checks staged MoonBit formatting,
  compiler warnings across all targets, and `pkg.generated.mbti` freshness. Pre-push runs `lint`,
  `validate`, and `test`.
- Never use `--no-verify`.
- `ci-ok` is the aggregate gate in `.github/workflows/ci.yml`.

## Releases

Releases run only through GitHub Actions (`.github/workflows/release.yml`) and follow
[.agents/skills/release-manager/SKILL.md](.agents/skills/release-manager/SKILL.md).

- Version `0.0.0` is the unpublished scaffold and must never be released.
- All workspace modules share one version, sourced from the root `moon.mod` and verified by
  `mise run validate:versions`.
- Ask the owner before opening or merging a release PR. Merging the release PR is the publication
  approval.
- Prepare a release locally with `mise run release:prepare -- X.Y.Z`, replace the highlights
  placeholder in `CHANGELOG.md`, run `mise run check` and `mise run test:scripts`, commit
  `chore(release): vX.Y.Z`, and open a PR.
- After merge, dispatch `.github/workflows/release.yml` with `dry_run=true` first, then
  `dry_run=false` once approved. Never publish from a workstation, and never overwrite tags or
  published versions.
