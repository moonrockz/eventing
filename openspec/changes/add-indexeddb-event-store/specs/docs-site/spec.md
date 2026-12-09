# Spec Delta

## MODIFIED Requirements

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
