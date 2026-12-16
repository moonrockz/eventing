# @moonrockz/eventing-git

Offline-first Git journal adapter for `@moonrockz/eventing` supporting:
- **Node.js Git CLI** (`@moonrockz/eventing-git`, `GitJournal.open`) — publishes to a dedicated orphan branch (such as `__mission-control__`) using Git plumbing without modifying the working tree or `.git/index`.
- **Zero-CLI GitHub REST on Node.js** (`@moonrockz/eventing-git`, `GitJournal.github`) — syncs directly against GitHub's Git Data REST API with either an in-memory queue or a durable `QueueDir` (`FileQueueStore`), requiring no `git` binary.
- **Zero-Node-dependency Edge / Workers** (`@moonrockz/eventing-git/github`, `GitHubJournal.open`) — pure ESM subpath with zero `node:*` imports running over standard Web `fetch` with an in-memory queue.
- **Offline-first Browser IndexedDB + `BroadcastChannel`** (`@moonrockz/eventing-git/browser`, `BrowserGitJournal.open`) — pure ESM subpath with zero `node:*` imports persisting pending queues and verified published objects in IndexedDB across page reloads and coordinating tabs over `BroadcastChannel`.

## Install

```bash
npm install @moonrockz/eventing @moonrockz/eventing-git
```

## Example (Zero-CLI GitHub REST on Edge or Node.js)

```ts
import { EventId, Result, StreamId } from "@moonrockz/eventing";
import {
  Batch,
  BatchId,
  Branch,
  GitHubJournal,
  GitHubOwner,
  GitHubRepo,
  GitHubToken,
  JournalEvent,
  Prefix,
} from "@moonrockz/eventing-git/github";

const journal = GitHubJournal.open({
  branch: Result.unwrap(Branch.parse("__mission-control__")),
  github: {
    owner: Result.unwrap(GitHubOwner.parse("moonrockz")),
    repo: Result.unwrap(GitHubRepo.parse("eventing")),
    token: Result.unwrap(GitHubToken.parse(process.env.GITHUB_TOKEN!)),
  },
});
if (!Result.isOk(journal)) throw new Error("open failed");

const batch = Batch.create({
  id: Result.unwrap(BatchId.parse("mc-1")),
  stream: Result.unwrap(StreamId.parse("mission/run-1")),
  base: Prefix.empty(),
  events: [
    JournalEvent.create({
      id: Result.unwrap(EventId.parse("mc-1-e1")),
      payload: new TextEncoder().encode("opened"),
    }),
  ],
});
if (!Result.isOk(batch)) throw new Error("invalid batch");

await journal.ok.append(batch.ok);
const synced = await journal.ok.sync();
```

## Example (Local Git CLI on Node.js)

```ts
import { Result } from "@moonrockz/eventing";
import { Branch, GitJournal } from "@moonrockz/eventing-git";

const branch = Branch.parse("__mission-control__");
if (!Result.isOk(branch)) throw new Error("invalid branch");

const journal = GitJournal.open({ directory: "/path/to/repo", branch: branch.ok });
```

## Example (Offline-First Browser IndexedDB + `BroadcastChannel`)

```ts
import { EventId, Result, StreamId } from "@moonrockz/eventing";
import {
  Batch,
  BatchId,
  Branch,
  BrowserChannelName,
  BrowserDbName,
  BrowserGitJournal,
  GitHubOwner,
  GitHubRepo,
  GitHubToken,
  JournalEvent,
  Prefix,
} from "@moonrockz/eventing-git/browser";

const opened = await BrowserGitJournal.open({
  branch: Result.unwrap(Branch.parse("__mission-control__")),
  database: Result.unwrap(BrowserDbName.parse("mission-control-git")),
  broadcastChannel: Result.unwrap(BrowserChannelName.parse("mission-control-sync")),
  github: {
    owner: Result.unwrap(GitHubOwner.parse("moonrockz")),
    repo: Result.unwrap(GitHubRepo.parse("eventing")),
    token: Result.unwrap(GitHubToken.parse(tokenFromUser)),
  },
});
if (!Result.isOk(opened)) throw new Error("open failed");
const journal = opened.ok;
const unsub = journal.subscribe((notif) => {
  console.log("Queue updated:", notif.version, notif.published);
});
```
