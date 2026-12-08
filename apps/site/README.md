# Eventing docs site

`moonrockz/eventing-site` is a private native consumer of the published
`moonrockz/telescope@0.7.0` package. Telescope supplies the shell, Smithy palette,
Markdown planner, API pages, search, browser controls, checks, serving and version
assembly. Published Eventing libraries have no site dependency.

## Consumer packages

| Package | Responsibility | Targets |
| --- | --- | --- |
| `policy` | Typed paths, ports, tree prefixes and CLI commands | all four |
| `providers` | Mermaid SVG and layers fence adapters | native |
| `runtime` | Git source policy, API index links and calls to the shared native host | native |
| `driver` | Build, check and serve executable | native |
| `assemble` | GitHub release selection, downloads and the shared assembly call | native |

`scripts/highlight.ts` adds dual-theme Shiki highlighting and renders unselected
external packages in API signatures as plain text. The source preflight rejects
untested MoonBit examples under `docs/` and drafts in `--main` builds.

The pinned Telescope release omits `/api/` from content-link route resolution.
The landing source uses the `eventing-route://api-index` compatibility
marker, which `runtime` rewrites to the active tree's `/api/` path and verifies
against the generated `api/index.html`.

## Build and preview

Run from the repository root:

```shell
mise run build:site
mise run check:site
mise run test:site
mise run dev:site
```

The build writes `_site/`. Preview serves
`http://127.0.0.1:4173/eventing/` and rebuilds when a site source changes.
Use `mise run dev:site -- --no-watch --port 4175` for a fixed preview on another
port, or `mise run test:site -- --port 4178` if port 4174 is busy.

## Version trees

```shell
mise run build:site -- --main --tree next
mise run check:site -- --tree next
mise run test:site -- --tree next
mise run build:site -- --main --tree 0.2
```

A minor-line build must match the root `moon.mod`. Main lives below `/next/`,
release lines below `/v/<minor>/`, and assembly writes root and `/latest/`
copies. Release discovery skips drafts, prereleases and lines below
`versions.since`.
