# docs-site Specification

## Purpose

Defines the Telescope-powered documentation and landing site for `moonrockz/eventing`, including the private `apps/site/` engine wrapper, Smithy-themed landing page, multi-package guides and API references, automated Shiki highlighting and Playwright accessibility verification, versioned GitHub Pages assembly, and CI/release workflow integration.

## Requirements

### Requirement: Private Telescope site engine with strict domain policy types
The repository SHALL include a private workspace member `apps/site/` (`moonrockz/eventing-site`) depending on `moonrockz/telescope@0.7.0`, `bobzhang/beautiful_mermaid@0.2.2`, and `moonbitlang/async@0.22.11`, SHALL keep `apps/site/policy` pure and four-target with smart-constructor CLI domain types (`LocalPath`, `Port`, `TreePrefix`, `BasePath`, `Command`), and SHALL keep `pkgs/eventing/moon.mod` untouched with zero external dependencies.

#### Scenario: Site policy types reject invalid CLI arguments and paths
- **WHEN** `apps/site/policy` parses an empty path, a path containing control characters, an out-of-range port, an invalid tree prefix, or an unknown command flag
- **THEN** parsing raises a typed `ArgumentError` without panicking across all four targets (`wasm`, `wasm-gc`, `js`, `native`)

#### Scenario: Core eventing library stays zero-dependency
- **WHEN** `mise run validate:packages` and `mise run check` run with `apps/site` registered in `moon.work`
- **THEN** `pkgs/eventing/moon.mod` has zero external dependencies and all four targets build and test with zero warnings

### Requirement: Source preflight policy and extension rendering
Before building HTML pages, `apps/site/runtime` SHALL enforce source policy rules on git-visible files (root containment, no `draft: true` on `--main`, no tracked `docs/superpowers/`, and `notest` on `moonbit`/`mbt` fences in `docs/*.md`), SHALL render `mermaid` fences to inline SVG with prefixed IDs and `layers` fences to structured HTML, and SHALL rewrite `eventing-route://api-index` to `/api/`.

#### Scenario: Untested MoonBit code fence in docs fails preflight
- **WHEN** a Markdown file under `docs/` contains a fenced `moonbit` block without `notest`
- **THEN** `apps/site/driver build` rejects the build with a clear diagnostic naming the file and line

#### Scenario: Mermaid and layers fences render without client JavaScript
- **WHEN** a documentation page contains `mermaid` and `layers` code fences
- **THEN** the built HTML contains inline SVG with prefixed element IDs and structured layer rows that render with JavaScript disabled

### Requirement: Eventing landing page, brand assets, guides, and API documentation
The site SHALL configure `site/site.json` for `https://moonrockz.github.io/eventing/` covering all five published packages (`eventing`, `eventing-sqlite`, `eventing-postgres`, `eventing-jsonl`, `eventing-indexeddb`) and their generated `moon doc` API references, SHALL render a Smithy-themed landing page (`site/pages/index.html`, `site/assets/landing.css`) with Moonrockz Eventing brand artwork (`site/assets/brand/`), and SHALL provide contributor and user documentation under `docs/`.

#### Scenario: Landing page and docs cover all four published modules
- **WHEN** `mise run build:site -- --main --tree next` builds the site
- **THEN** `_site/next/` contains the landing page with mascot artwork, guide pages under `/docs/guides/`, architecture overview under `/docs/design/overview/`, package guides under `/docs/packages/`, and generated API references under `/api/`

#### Scenario: Landing page and docs cover eventing-indexeddb
- **WHEN** `mise run build:site -- --main --tree next` builds the site with `eventing-indexeddb` registered
- **THEN** `_site/next/` includes `/docs/packages/eventing-indexeddb/`, generated API references for `moonrockz/eventing-indexeddb` and `moonrockz/eventing-indexeddb/core`, and updated storage guide coverage

#### Scenario: Output passes link check, Shiki highlighting, gzip budget, and Playwright checks
- **WHEN** `mise run build:site -- --main --tree next` and `mise run test:site -- --tree next` execute
- **THEN** all internal links and API anchors resolve, Shiki highlights code blocks for light and dark themes, `assets/islands.js` stays within the 27 KiB gzip budget, and Playwright verifies light/dark contrast, keyboard focus rings, mobile layout with zero horizontal overflow, search, and no-JavaScript rendering

### Requirement: Versioned site assembly, mise file tasks, and GitHub Actions integration
The repository SHALL expose executable mise file tasks (`build:site`, `check:site`, `test:site`, `assemble:site`, `dev:site`) delegating to MoonBit scripts (`scripts/site.mbtx`, `scripts/serve-site.mbtx`), SHALL add `minor` output to `scripts/versions.mbtx` and asset attachment support to `scripts/release.mbtx`, and SHALL integrate `.github/workflows/site-build.yml`, `site-asset.yml`, and `site.yml` into `ci.yml` (`ci-ok`) and `release.yml`.

#### Scenario: Pull requests validate the site through ci-ok without deploying
- **WHEN** a pull request triggers `.github/workflows/ci.yml`
- **THEN** the `site` job calls `site-build.yml` with `pages: false` and `ci-ok` requires `site` to pass without needing `pages: write` permission

#### Scenario: Releases attach site archive assets and re-deploy versioned GitHub Pages
- **WHEN** `.github/workflows/release.yml` runs on `main`
- **THEN** `site-asset.yml` builds and packs `site-<minor>.tar.gz` during both dry-run and publish runs, and non-dry-run publication attaches `site-<minor>.tar.gz` to the GitHub Release and dispatches `site.yml` to publish the assembled versioned site
