# @moonrockz/eventing-git

Offline-first Git journal adapter for `@moonrockz/eventing` on Node.js (`>= 22.12.0`).

Queues complete event batches locally and publishes them to a dedicated orphan branch on `origin` (such as `__mission-control__`) using Git plumbing without modifying the working tree or `.git/index`.

## Install

```bash
npm install @moonrockz/eventing @moonrockz/eventing-git
```

## Example

```ts
import { EventId, Result, StreamId } from "@moonrockz/eventing";
import {
  Batch,
  BatchId,
  Branch,
  GitJournal,
  JournalEvent,
  Prefix,
} from "@moonrockz/eventing-git";

const branch = Branch.parse("__mission-control__");
if (!Result.isOk(branch)) throw new Error("invalid branch");

const journal = GitJournal.open({ directory: "/path/to/repo", branch: branch.ok });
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
