# Design: Documentation and Landing Site (`add-docs-site`)

## Context

`moonrockz/moon-lander` and `moonrockz/mission-control` share one documentation site architecture powered by `moonrockz/telescope` (which bundles the Smithy light/dark palette, HTML shell, Markdown planner, `moon doc` API reference renderer, search/theme/version-switcher islands, link checker, loopback dev server, and versioned minor-line site assembler). `moonrockz/eventing` adopts the same engine and conventions while preserving its strict workspace boundaries (`pkgs/eventing/` stays pure, four-target, and zero-dependency; automation lives in executable `.config/mise/tasks/` file tasks calling `.mbtx` scripts through `scripts/toolchain.mbtx`).

## Architecture Overview

```text
site/
  site.json                  # Telescope schema_version 1 config (base_path /eventing/, 4 packages + 4 API roots)
  pages/index.html           # Landing fragment (.ev-home) styled with Smithy CSS variables
  assets/landing.css         # Scoped landing styles consuming Telescope tokens
  assets/brand/              # logo-64.png, favicon.ico, icon PNGs, 512x512 mascot.png
docs/
  WRITING_FOR_THE_SITE.md    # Authoring rules and local preview guide
  guides/                    # getting-started.md, deciders-and-projections.md, storage-adapters.md
  design/overview.md         # Architecture overview (functional core, imperative shell, adapters)
  assets/brand/              # 1024x1024 originals + icons/ (excluded from site discovery)
apps/site/                   # Private native workspace member (moonrockz/eventing-site)
  policy/                    # Four-target pure CLI parser with smart constructors (LocalPath, Port, TreePrefix, BasePath, Command)
  providers/                 # Native @extensions.Registry: mermaid (beautiful_mermaid + SVG id prefixing) + layers
  runtime/                   # Native preflight policy, git-clean config rewriting, @host.build/check/serve, api-index link finish
  driver/                    # Native executable delegating CLI args to runtime::run
  assemble/                  # Native executable fetching release site-<minor>.tar.gz assets and assembling versioned _site/
  scripts/                   # Shiki highlight.ts (+ highlight.test.ts), gzip-size.ts, Playwright browser-test.ts
```

## Decisions

- **Engine (`Call`):** Use `moonrockz/telescope@0.7.0`, `bobzhang/beautiful_mermaid@0.2.2`, and `moonbitlang/async@0.22.11` in `apps/site/moon.mod` (`private = true`, `preferred_target = "native"`). Rationale: matches `moon-lander` on MoonBit `1.0.0-rc1` and avoids vendoring a custom static site generator while sharing the Smithy palette and versioned Pages assembler.
- **Domain Modeling (`Call`):** Adopt `mission-control`'s strict smart-constructor policy types (`LocalPath`, `Port`, `TreePrefix`, `BasePath`, `Command`, `MinorLine`, `ReleaseVersion`, `BrowserPort`, `ExitCode`, `SiteError`) rather than public raw fields or tuples, satisfying `CODING_STANDARDS.md`.
- **Route Marker (`Call`):** Use `eventing-route://api-index` in `site/pages/index.html` and rewrite it in `apps/site/runtime/api_index.mbt` after `@host.build` verifies `api/index.html` exists, matching Telescope `0.7.0`'s route resolution model in `mission-control` and `moon-lander`.
- **Versioning Floor (`Call`):** Set `versions.since = "0.3"` in `site/site.json` because `v0.1.0` and `v0.2.0` shipped prior to `site-asset.yml` and carry no `site-<minor>.tar.gz` release asset; `assemble:site` treats missing assets at or above `versions.since` as a hard error, so starting at `0.3` cleanly serves `next` at both root and `/next/` until `v0.3.0` ships with `site-0.3.tar.gz`.
- **Mise Tasks (`Owner`):** Expose `build:site`, `check:site`, `test:site`, `assemble:site`, and `dev:site` as executable file tasks under `.config/mise/tasks/` calling `exec moonx scripts/toolchain.mbtx scripts/site.mbtx ...` or `scripts/serve-site.mbtx` (no `[tasks]` entries in `.config/mise/config.toml`).
- **Workspace Isolation (`Owner`):** Add `./apps/site` to `moon.work` and enforce in `scripts/validate-packages.mbtx` that only `apps/site` may import `moonrockz/telescope` or `bobzhang/beautiful_mermaid`, while `pkgs/eventing/` keeps zero external dependencies.

## Invariants

1. `pkgs/eventing/moon.mod` MUST keep zero external dependencies and build/test across `wasm`, `wasm-gc`, `js`, and `native`.
2. `apps/site/policy` MUST remain pure and build/test across all four targets (`wasm`, `wasm-gc`, `js`, `native`).
3. Every `moonbit`/`mbt` fenced code block in `docs/*.md` (excluding `.mbt.md`) MUST carry `notest` so uncompiled documentation examples are explicit; compiled examples live in `pkgs/*/README.mbt.md`.
4. `docs/superpowers/` MUST be rejected if tracked in git; `docs/assets` MUST be excluded from site page discovery.
5. `assets/islands.js` gzipped size MUST stay under 27 KiB (warning at 25 KiB).
6. `.github/workflows/site-build.yml` and `site-asset.yml` MUST run with `permissions: contents: read`; only `site.yml`'s `deploy` job holds `pages: write` and `id-token: write`.
7. `ci.yml` MUST include the `site` job in `needs` of `ci-ok` with no path filter so `ci-ok` never hangs on docs-free pull requests.
