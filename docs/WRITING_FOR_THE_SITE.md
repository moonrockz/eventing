---
title: Writing for the site
summary: Where site content goes, how to write a page, and how to preview and check it.
---
# Writing for the site

This guide explains how to add content to the Eventing docs site. Write all
content in ASD-STE100 Simplified Technical English. Use short sections, and mix
prose with tables, code and diagrams.

## Where content goes

| Content | Location | Route on the site |
| --- | --- | --- |
| User docs | a Markdown file below `docs/` | `/docs/<path>/` |
| Package guide | the `README.md` or `README.mbt.md` of a package listed in `packages` of `site/site.json` | `/docs/packages/<name>/` |
| Article | a dated file in `site/articles/` | `/articles/<name>/` |
| Landing page | `site/pages/index.html` | `/` |
| Site settings and sidebar | `site/site.json` | none |
| Static deployment assets | `site/assets/` | `/assets/<path>` |

The build reads only these sources. A file below `docs/` is a page. A link from
a page to a file that is not a page goes to the file on GitHub.

The shared site engine is `moonrockz/telescope@0.7.0`. Eventing supplies its
landing content, scoped landing styles, Mermaid/layers adapters and source
rules. The shared shell supplies the Smithy palette, navigation, search and
theme controls.

## Landing page and brand assets

Edit `site/pages/index.html` for landing content and `site/assets/landing.css`
for its layout. Scope styles below `.ev-home` and use Telescope's theme tokens
so the documentation and landing page keep the same light and dark colors. Use
logical routes such as `/docs/`; the build adds the active tree base.

For the API index only, use `eventing-route://api-index` until Telescope accepts
`/api/` in content-link resolution. The native compatibility pass turns that
marker into the active tree's `/api/` link and checks the generated target.
Ordinary API package and item links keep the `api:` syntax described below.

Keep full-size brand originals in `docs/assets/brand/`. Files below
`docs/assets/` are assets, not documentation pages. Deployment copies live in
`site/assets/brand/`, outside that excluded directory. Configure the header and
favicon with `header_logo` and `favicon` in `site/site.json`.

## Front matter

Start each page with front matter between two `---` lines.

```yaml
---
title: Architecture overview
summary: How Eventing separates its pure functional core from storage shells.
order: 1
---
```

| Key | Use |
| --- | --- |
| `title` | The page title in the sidebar, the tab and search results |
| `summary` | One sentence for search results and the feed |
| `order` | The position of the page in its sidebar group; a lower number comes first |
| `status` | Only `proposed`. The page shows a banner and the sidebar shows a badge. |
| `date`, `authors`, `draft` | For articles |

The build fails on an unknown key.

## The sidebar

The `nav` key of `site/site.json` sets the sidebar groups. Each group has a
label and a list of items. An item is a top-level file or directory below
`docs/`, for example `guides/`, `design/` or `WRITING_FOR_THE_SITE.md`.

```json
"nav": [
  { "group": "Guides", "items": ["guides/"] },
  { "group": "Design", "items": ["design/"] },
  { "group": "Packages", "items": ["packages/"] },
  { "group": "Contribute", "items": ["WRITING_FOR_THE_SITE.md"] }
]
```

The build fails when an item matches no page, or when a top-level page or
directory is not in `nav`. When you add a new top-level page, add it to `nav`
in the same pull request.

## Links

Write links as relative paths to the source file, so the same link works on
GitHub and on the site.

| You write | The site shows |
| --- | --- |
| `[Architecture overview](design/overview.md)` | a link to the page route |
| `[Design principles](design/overview.md#design-principles)` | a link to the heading anchor; the build checks that it exists |
| `[README](../README.md)` | a link to the file on GitHub, because it is not a page |
| `[MoonBit](https://docs.moonbitlang.com)` | the same external link |

Example: the [Architecture overview](design/overview.md) explains the layers.

A link to a path that does not exist, or that leaves the repository, fails the
build. Each internal link on the site starts with the site base path. The build
adds it, so do not write `/eventing/` yourself.

## API links

To link to an API reference page, use a Markdown link with the target
`api:<package path>`. Add `#<item>` to go to an item, or `#<Type>.<method>` to
go to a method.

```text
[`EventStoreError`](api:moonrockz/eventing#EventStoreError)
[`Decider`](api:moonrockz/eventing#Decider)
[the JSONL API](api:moonrockz/eventing-jsonl)
```

This link goes to [`EventStoreError`](api:moonrockz/eventing#EventStoreError).
The build fails when the package has no API page, or when the page has no item
or method with that name.

## Building blocks

Each building block is plain Markdown. The build turns it into HTML. A page
needs no JavaScript to show a block.

### Diagram

Write a `mermaid` block. The build draws it as an SVG image, so the page loads
no diagram script.

```mermaid
flowchart LR
  Source[Markdown source] --> Build[build:site]
  Build --> Site[Static site]
```

### Layer stack

Write a `layers` block with one `name | detail` line for each layer. The first
line is the top layer.

```layers
Site | Static HTML, SVG diagrams and search index
Telescope | Shared shell, navigation and API renderer
Sources | docs/, package READMEs and moon doc metadata
```

### Callout

Use the GitHub alert syntax (`NOTE`, `TIP`, `IMPORTANT`, `WARNING`, `CAUTION`).

> [!TIP]
> Run `mise run dev:site` to preview your changes locally before you push.

## Code examples

The build does not compile code in a page below `docs/`. In a page below
`docs/`, a `moonbit` or `mbt` block must say `notest`. Put runnable `mbt check`
examples in package `README.mbt.md` files.

````text
```moonbit notest
let version = @eventing.version()
```
````

## Planning documents

Local AI planning documents belong in `.dev/` (gitignored), never in `docs/`.
The build rejects any tracked or unexcluded file under `docs/superpowers/`.

## Preview and check

Run these tasks from the repository root.

| Task | What it does |
| --- | --- |
| `mise run dev:site` | Builds the site, serves it at `http://127.0.0.1:4173/eventing/` and rebuilds when a source file changes |
| `mise run build:site -- --main` | Builds the site as `main` does, into `_site/` |
| `mise run check:site` | Checks the built site: links, titles, the feed and planning documents |
| `mise run test:site` | Tests the site packages, highlighting and browser behavior against the built site |

Use `mise run test:site -- --port 4178` if another project uses the default
browser test port, 4174.
