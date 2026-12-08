# Tasks

## 1. Brand artwork and site static assets

Bead: `eventing-yo8.1`

- [x] 1.1 Generate Moonrockz Eventing brand originals (`docs/assets/brand/eventing-mark.png`, `docs/assets/brand/eventing-icon.png`), derive multi-size icons (`favicon-16.png`, `favicon-32.png`, `favicon-48.png`, `logo-64.png`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`, `favicon.ico`) and `512x512` `site/assets/brand/mascot.png`, and document brand assets in `docs/assets/brand/README.md`.

## 2. Private `apps/site/` Telescope engine wrapper

Bead: `eventing-yo8.2`

- [ ] 2.1 Register `./apps/site` in `moon.work`, add `_site/` to `.gitignore`, pin `bun = "1.4.5"` in `.config/mise/config.toml`, and create `apps/site/moon.mod`, `apps/site/package.json`, `apps/site/bun.lock`, and `apps/site/README.md`.
- [ ] 2.2 Implement `apps/site/policy` (four-target smart-constructor CLI types and unit tests), `apps/site/providers` (`mermaid` and `layers` extensions), `apps/site/runtime` (preflight source policy, git-clean config rewriting, `api_index` rewrite, `build`/`check`/`serve`), `apps/site/driver`, and `apps/site/assemble` (typed `MinorLine`/`ReleaseVersion` semver assembly), plus commit all `pkg.generated.mbti` files.
- [ ] 2.3 Add `apps/site/scripts/` (`highlight.ts`, `highlight.test.ts`, `gzip-size.ts`, `browser-test.ts`) and verify `node --test apps/site/scripts/highlight.test.ts` and `moon test` on `apps/site`.

## 3. Site automation scripts and mise file tasks

Bead: `eventing-yo8.3`

- [ ] 3.1 Add `minor` subcommand to `scripts/versions.mbtx`, optional release asset support to `scripts/release.mbtx`, and telescope/mermaid import boundary guard to `scripts/validate-packages.mbtx`.
- [ ] 3.2 Implement `scripts/site.mbtx` and `scripts/serve-site.mbtx` with inline tests, and add executable mise file tasks `.config/mise/tasks/{build/site,check/site,test/site,assemble/site,dev/site}`; verify with `mise run test:scripts`.

## 4. Landing page, guides, design docs, and package READMEs

Bead: `eventing-yo8.4`

- [ ] 4.1 Create `site/site.json`, `site/pages/index.html`, and `site/assets/landing.css` (using Smithy palette CSS variables, `.ev-*` scoped layout, `eventing-route://api-index`, mascot artwork, and cards for all four modules).
- [ ] 4.2 Author `docs/WRITING_FOR_THE_SITE.md`, `docs/guides/getting-started.md`, `docs/guides/deciders-and-projections.md`, `docs/guides/storage-adapters.md`, and `docs/design/overview.md` (with Mermaid diagrams and `layers` blocks), and ensure all four `pkgs/*/README.mbt.md` files render cleanly as package guides.

## 5. GitHub Actions workflows, Strict verification, and review

Bead: `eventing-yo8.5`

- [ ] 5.1 Add `.github/workflows/site.yml`, `.github/workflows/site-build.yml`, and `.github/workflows/site-asset.yml`, wire `site` into `ci.yml` (`needs` of `ci-ok`), and wire `site-asset.yml` + asset attachment + `site.yml` dispatch into `release.yml`.
- [ ] 5.2 Run full Strict verification (`mise run check`, `mise run test:scripts`, `mise run build:site -- --main --tree next`, `mise run check:site -- --tree next`, `mise run test:site -- --tree next`), confirm `pkgs/eventing/moon.mod` stays zero-dependency, and complete read-only `code-review` checklist.
