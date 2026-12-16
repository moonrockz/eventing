import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import * as fs from "node:fs/promises";
import * as os from "node:os";
import * as path from "node:path";
import { describe, it } from "node:test";
import { promisify } from "node:util";
import { EventId, Result, StreamId } from "@moonrockz/eventing";
import {
  Attempts,
  Batch,
  BatchId,
  Branch,
  Cursor,
  GitJournal,
  InMemoryGitRemote,
  JournalEvent,
  Prefix,
  ReplayDecision,
} from "@moonrockz/eventing-git";

const execFileAsync = promisify(execFile);

function unwrap<T, E>(r: Result<T, E>): T {
  if (Result.isOk(r)) return r.ok;
  throw new Error(`Unexpected err: ${JSON.stringify(r.err)}`);
}

async function runGit(cwd: string, args: string[]): Promise<string> {
  const env: NodeJS.ProcessEnv = {};
  for (const [k, v] of Object.entries(process.env)) {
    if (v !== undefined && !k.toUpperCase().startsWith("GIT_")) {
      env[k] = v;
    }
  }
  env["GIT_AUTHOR_NAME"] = "Eventing TS Test";
  env["GIT_AUTHOR_EMAIL"] = "ts-test@localhost";
  env["GIT_COMMITTER_NAME"] = "Eventing TS Test";
  env["GIT_COMMITTER_EMAIL"] = "ts-test@localhost";
  env["GIT_TERMINAL_PROMPT"] = "0";
  const { stdout } = await execFileAsync(
    "git",
    [
      "-c",
      "user.name=Eventing TS Test",
      "-c",
      "user.email=ts-test@localhost",
      "-c",
      "commit.gpgSign=false",
      "-c",
      "core.hooksPath=/dev/null",
      ...args,
    ],
    { cwd, env },
  );
  return stdout.trimEnd();
}

describe("@moonrockz/eventing-git", () => {
  it("validates Branch, Attempts, BatchId, Batch, and Cursor boundaries", () => {
    assert.equal(unwrap(Branch.parse("__mission-control__")), "__mission-control__");
    assert.equal(unwrap(Branch.parse("_meta")), "_meta");
    assert.equal(unwrap(Branch.parse("events")), "events");

    for (const bad of ["", "_", "__", "_-", "-flag", "1", "a/b", "a..b"]) {
      const r = Branch.parse(bad);
      assert.equal(Result.isOk(r), false, `expected ${bad} to be rejected`);
      if (!Result.isOk(r)) {
        assert.deepEqual(r.err, { invalidBranch: { value: bad } });
      }
    }

    assert.equal(unwrap(Attempts.parse(1)), 1);
    assert.equal(unwrap(Attempts.parse(16)), 16);
    assert.equal(Result.isOk(Attempts.parse(0)), false);
    assert.equal(Result.isOk(Attempts.parse(17)), false);
    assert.equal(Result.isOk(Attempts.parse(1.5)), false);

    assert.equal(Result.isOk(BatchId.parse("")), false);
    assert.equal(Result.isOk(Cursor.decode("not-json")), false);

    const emptyBatch = Batch.create({
      id: unwrap(BatchId.parse("empty")),
      stream: unwrap(StreamId.parse("s1")),
      base: Prefix.empty(),
      events: [],
    });
    assert.equal(Result.isOk(emptyBatch), false);
  });

  it("publishes and reconciles on an orphan __mission-control__ branch across two real Git clones", async () => {
    const root = await fs.mkdtemp(path.join(os.tmpdir(), "eventing-ts-git-"));
    try {
      await runGit(root, ["init", "--bare", "-b", "main", "origin.git"]);
      await runGit(root, ["clone", "origin.git", "west"]);
      const westDir = path.join(root, "west");
      const eastDir = path.join(root, "east");
      await runGit(westDir, ["commit", "--allow-empty", "-m", "Product root"]);
      await runGit(westDir, ["push", "origin", "main"]);
      await runGit(root, ["clone", "origin.git", "east"]);

      const headBefore = await runGit(westDir, ["rev-parse", "HEAD"]);
      const branch = unwrap(Branch.parse("__mission-control__"));
      const west = unwrap(GitJournal.open({ directory: westDir, branch }));
      const east = unwrap(GitJournal.open({ directory: eastDir, branch }));

      const rawBytes = new Uint8Array([0, 255, 42, 7]);
      const ev = JournalEvent.create({
        id: unwrap(EventId.parse("mc-1-e1")),
        payload: rawBytes,
      });
      // Mutating caller buffer must not mutate JournalEvent payload
      rawBytes[0] = 99;
      assert.deepEqual(ev.toBytes(), new Uint8Array([0, 255, 42, 7]));

      const batch1 = unwrap(
        Batch.create({
          id: unwrap(BatchId.parse("mc-1")),
          stream: unwrap(StreamId.parse("mission/run-1")),
          base: Prefix.empty(),
          events: [ev],
        }),
      );

      const q1 = unwrap(await west.append(batch1));
      assert.ok("queued" in q1);
      const preview = unwrap(await west.preview(batch1.stream));
      assert.equal(preview.length, 1);

      // Lost-acknowledgment path: prepare + push, then recover via sync
      const prepared = unwrap(await west.prepare());
      assert.equal(prepared.additions.length, 1);
      const pushRes = unwrap(await prepared.push());
      assert.ok("sent" in pushRes);

      const eastSynced = unwrap(await east.sync());
      assert.ok("confirmed" in eastSynced.outcome);
      assert.equal(eastSynced.revision.entries.length, 1);
      assert.deepEqual(
        eastSynced.revision.entries[0]?.batch.events[0]?.toBytes(),
        new Uint8Array([0, 255, 42, 7]),
      );

      const westRecovered = unwrap(await west.sync());
      assert.ok("confirmed" in westRecovered.outcome);
      assert.equal(westRecovered.pending.length, 0);
      assert.equal(
        westRecovered.revision.commitId,
        eastSynced.revision.commitId,
      );

      // Verify orphan branch exists on origin and product HEAD is untouched
      const remoteTip = await runGit(path.join(root, "origin.git"), [
        "rev-parse",
        "--verify",
        "refs/heads/__mission-control__",
      ]);
      assert.equal(remoteTip, eastSynced.revision.commitId);
      assert.equal(await runGit(westDir, ["rev-parse", "HEAD"]), headBefore);

      // Cursor scan resumes incrementally after first batch
      const cursor1 = unwrap(Cursor.decode(eastSynced.revision.cursor));
      const base = eastSynced.revision.streams[0]?.tail;
      assert.ok(base);
      const batch2 = unwrap(
        Batch.create({
          id: unwrap(BatchId.parse("mc-2")),
          stream: batch1.stream,
          base,
          events: [
            JournalEvent.create({
              id: unwrap(EventId.parse("mc-2-e1")),
              payload: new TextEncoder().encode("second"),
            }),
          ],
        }),
      );
      unwrap(await east.append(batch2));
      unwrap(await east.sync());
      unwrap(await west.sync());
      const scanned = unwrap(await west.scan({ after: cursor1 }));
      assert.equal(scanned.entries.length, 1);
      assert.equal(scanned.entries[0]?.batch.id, "mc-2");
    } finally {
      await fs.rm(root, { recursive: true, force: true });
    }
  });

  it("handles replay approval and fails closed on throwing or async replay callbacks in memory", async () => {
    const remote = InMemoryGitRemote.create();
    const branch = unwrap(Branch.parse("__mission-control__"));
    const west = unwrap(GitJournal.inMemory({ remote, branch }));
    const east = unwrap(GitJournal.inMemory({ remote, branch }));
    const stream = unwrap(StreamId.parse("orders"));

    const start = unwrap(
      Batch.create({
        id: unwrap(BatchId.parse("start")),
        stream,
        base: Prefix.empty(),
        events: [
          JournalEvent.create({
            id: unwrap(EventId.parse("s-1")),
            payload: new TextEncoder().encode("init"),
          }),
        ],
      }),
    );
    unwrap(await west.append(start));
    const initial = unwrap(await west.sync());
    unwrap(await east.sync());
    const base = initial.revision.streams[0]?.tail;
    assert.ok(base);

    const westNext = unwrap(
      Batch.create({
        id: unwrap(BatchId.parse("west-next")),
        stream,
        base,
        events: [
          JournalEvent.create({
            id: unwrap(EventId.parse("w-1")),
            payload: new TextEncoder().encode("west"),
          }),
        ],
      }),
    );
    const eastNext = unwrap(
      Batch.create({
        id: unwrap(BatchId.parse("east-next")),
        stream,
        base,
        events: [
          JournalEvent.create({
            id: unwrap(EventId.parse("e-1")),
            payload: new TextEncoder().encode("east"),
          }),
        ],
      }),
    );

    const unrelatedStream = unwrap(StreamId.parse("invoices"));
    const unrelatedBatch = unwrap(
      Batch.create({
        id: unwrap(BatchId.parse("inv-1")),
        stream: unrelatedStream,
        base: Prefix.empty(),
        events: [
          JournalEvent.create({
            id: unwrap(EventId.parse("inv-e1")),
            payload: new TextEncoder().encode("invoice"),
          }),
        ],
      }),
    );

    unwrap(await west.append(unrelatedBatch));
    unwrap(await west.append(westNext));
    unwrap(await east.append(eastNext));
    unwrap(await east.sync());

    // 1. Throwing replay callback fails closed, does not push unrelated streams, and preserves pending queue
    const throwRes = await west.sync({
      replay: () => {
        throw new Error("boom in replay");
      },
    });
    assert.equal(Result.isOk(throwRes), false);
    if (!Result.isOk(throwRes)) {
      assert.ok("callbackError" in throwRes.err);
    }
    assert.equal(unwrap(await west.pending()).length, 2);
    assert.equal(unwrap(await east.sync()).revision.entries.length, 2);

    // 2. Async/Promise replay callback (both resolved and rejected) fails closed without unhandled rejection
    const asyncRes = await west.sync({
      replay: (() =>
        Promise.resolve(
          ReplayDecision.acceptReplay(),
        )) as unknown as () => ReplayDecision,
    });
    assert.equal(Result.isOk(asyncRes), false);
    if (!Result.isOk(asyncRes)) {
      assert.ok("callbackError" in asyncRes.err);
    }
    assert.equal(unwrap(await west.pending()).length, 2);

    const unhandled: unknown[] = [];
    const onUnhandled = (reason: unknown): void => {
      unhandled.push(reason);
    };
    process.on("unhandledRejection", onUnhandled);
    try {
      const rejectedAsyncRes = await west.sync({
        replay: (async () => {
          throw new Error("async boom in replay");
        }) as unknown as () => ReplayDecision,
      });
      assert.equal(Result.isOk(rejectedAsyncRes), false);
      if (!Result.isOk(rejectedAsyncRes)) {
        assert.ok("callbackError" in rejectedAsyncRes.err);
      }
      // Yield a macrotask turn so any unhandled rejection would surface
      await new Promise((resolve) => setTimeout(resolve, 10));
      assert.equal(unhandled.length, 0);
      assert.equal(unwrap(await west.pending()).length, 2);
    } finally {
      process.off("unhandledRejection", onUnhandled);
    }

    // 3. Valid synchronous replay callback is invoked exactly once and publishes cleanly
    let replayCalls = 0;
    const okRes = unwrap(
      await west.sync({
        replay: (batch, seen) => {
          replayCalls += 1;
          return batch.id === "west-next" && seen.length === 2
            ? ReplayDecision.acceptReplay()
            : ReplayDecision.rejectReplay();
        },
      }),
    );
    assert.equal(replayCalls, 1);
    assert.ok("confirmed" in okRes.outcome);
    assert.equal(okRes.pending.length, 0);
    assert.equal(okRes.revision.entries.length, 4);
  });
});
