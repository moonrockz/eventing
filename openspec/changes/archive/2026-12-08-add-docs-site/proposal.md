# Proposal: Add Documentation and Landing Site (`add-docs-site`)

## Why

`moonrockz/eventing` now ships four published MoonBit modules (`moonrockz/eventing`, `moonrockz/eventing-sqlite`, `moonrockz/eventing-postgres`, and `moonrockz/eventing-jsonl`) at `v0.2.0`, but it has no public documentation and landing site on GitHub Pages. Sibling Moonrockz projects (`moonrockz/moon-lander`, `moonrockz/mission-control`, and `moonrockz/smithy`) publish a unified documentation site built on the Smithy visual palette and Moonrockz pink-bunny branding via `moonrockz/telescope` with versioned minor-line archives, generated API references, syntax highlighting, link checks, and Playwright browser accessibility tests.

## What Changes

- Add a private native workspace member `apps/site/` (`moonrockz/eventing-site`) built on `moonrockz/telescope@0.7.0`, `bobzhang/beautiful_mermaid@0.2.2`, and `moonbitlang/async@0.22.11` with five packages (`policy`, `providers`, `runtime`, `driver`, `assemble`) and Bun/Shiki/Playwright verification scripts (`highlight.ts`, `highlight.test.ts`, `gzip-size.ts`, `browser-test.ts`).
- Add Eventing brand assets under `docs/assets/brand/` (originals and icon derivations) and `site/assets/brand/` (`logo-64.png`, `favicon.ico`, derived icon PNGs, and `mascot.png`).
- Add `site/site.json`, `site/pages/index.html`, and `site/assets/landing.css` presenting the Eventing hero, install command, module cards for all four packages, and architecture call-to-action using Telescope's Smithy light/dark palette tokens.
- Add user guides and architecture documentation under `docs/` (`docs/WRITING_FOR_THE_SITE.md`, `docs/guides/getting-started.md`, `docs/guides/deciders-and-projections.md`, `docs/guides/storage-adapters.md`, `docs/design/overview.md`) plus generated package guides from `pkgs/*/README.mbt.md` and generated API documentation for all four modules.
- Add cross-platform MoonBit task scripts (`scripts/site.mbtx`, `scripts/serve-site.mbtx`), `minor` subcommand to `scripts/versions.mbtx`, release asset attachment support to `scripts/release.mbtx`, `bun` pin in `.config/mise/config.toml`, and executable mise tasks under `.config/mise/tasks/` (`build:site`, `check:site`, `test:site`, `assemble:site`, `dev:site`).
- Add GitHub Actions workflows (`.github/workflows/site.yml`, `.github/workflows/site-build.yml`, `.github/workflows/site-asset.yml`) wired into `ci.yml` (`ci-ok`) and `release.yml`.

## Capabilities

### New Capabilities

- `docs-site`: Telescope-powered landing page, multi-package guides, generated API reference, Shiki dual-theme highlighting, Mermaid/layer extensions, versioned minor-line Pages assembly, Playwright accessibility verification, and CI/release workflow integration for `moonrockz/eventing`.

### Modified Capabilities

- None. `pkgs/eventing/` remains untouched with zero external dependencies across all four targets (`wasm`, `wasm-gc`, `js`, `native`).

## Impact

- Workspace root: `moon.work` adds `./apps/site`; `.gitignore` adds `_site/`; `.config/mise/config.toml` pins `bun = "1.4.5"`.
- Zero impact on published runtime libraries: `apps/site` is `private = true` and `pkgs/eventing/moon.mod` keeps zero external dependencies.
- CI and Release: `ci.yml` adds the `site` job to `ci-ok`; `release.yml` builds and attaches `site-<minor>.tar.gz` to GitHub Releases and dispatches `site.yml` after publication.
