---
type: Roadmap
title: Git Journal User-Journey Roadmap
description: Four-journey progression separating moonrockz/eventing-git from the git CLI, optimized for GitHub first.
---

# Git Journal User-Journey Roadmap

The `eventing-git` backend roadmap sequences work around unlocked user journeys
on top of the stable [GitBackend ports](/git-journal/backend-ports.md).

## Journey 1 — Server CLI across MoonBit and TypeScript (Implemented)

- **Targets:** `native`, `wasm`, Node.js/Bun `js`, `@moonrockz/eventing-git`,
  and four-target `InMemoryGitBackend` conformance.
- **Unlocked experience:** Use `eventing-git` identically from MoonBit servers
  and Node.js TypeScript against local Git repositories without modifying the
  product checkout.

## Journey 2 — Zero-CLI GitHub Server and Edge (Implemented)

- **Targets:** `native`, `wasm`, and `js` servers, containers, and edge workers
  with a GitHub token and no `git` binary or local clone, plus four-target
  `GitHubRemoteStore` conformance on `wasm-gc`.
- **Unlocked experience:** Compose `MemoryQueueStore` or durable
  `FileQueueStore` with `GitHubRemoteStore` + `AsyncHttpTransport`
  (`moonbitlang/async/http`), or import zero-Node-dependency
  `@moonrockz/eventing-git/github` on Node.js, Bun, Deno, or Cloudflare Workers.

## Journey 3 — Offline-First Browser and `wasm-gc` (Next)

- **Targets:** Browser `js` (`@moonrockz/eventing-git/browser`) and `wasm-gc`.
- **Unlocked experience:** Queue batches offline in browser IndexedDB and sync
  directly to GitHub over `fetch` (or a thin auth proxy) reusing
  `GitHubRemoteStore` with full conflict and replay handling.

## Journey 4 — Pure `.git/` ODB and Universal Smart HTTP

- **Targets:** Self-hosted GitLab, Gitea, Forgejo, air-gapped repos, and
  high-throughput local writers.
- **Unlocked experience:** Replace local CLI calls with a pure MoonBit loose and
  packfile v2 ODB (`FsOdbLocalStore`) and add vendor-neutral Git Smart HTTP
  (`git-upload-pack` / `git-receive-pack`).

See [Eventing Knowledge Bundle](/index.md) and
[Git Journal Domain Vocabulary](/git-journal/domain-vocabulary.md).
