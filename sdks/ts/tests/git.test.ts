import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import * as crypto from "node:crypto";
import * as fs from "node:fs/promises";
import * as http from "node:http";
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
  GitHubApiBase,
  GitHubOwner,
  GitHubRepo,
  GitHubToken,
  GitJournal,
  InMemoryGitRemote,
  JournalEvent,
  Prefix,
  QueueDir,
  ReplayDecision,
} from "@moonrockz/eventing-git";
import {
  Branch as EdgeBranch,
  Batch as EdgeBatch,
  BatchId as EdgeBatchId,
  GitHubApiBase as EdgeGitHubApiBase,
  GitHubJournal,
  GitHubOwner as EdgeGitHubOwner,
  GitHubRepo as EdgeGitHubRepo,
  GitHubToken as EdgeGitHubToken,
  JournalEvent as EdgeJournalEvent,
  Prefix as EdgePrefix,
} from "@moonrockz/eventing-git/github";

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

  it("syncs zero-CLI over HTTP via @moonrockz/eventing-git/github and GitJournal.github with durable FileQueueStore reopen", async () => {
    const secret = "ghp_ts_zero_cli_secret_token";
    const refs = new Map<string, string>();
    const commits = new Map<
      string,
      { tree: string; parents: string[]; message: string }
    >();
    const trees = new Map<
      string,
      { path: string; mode: string; type: string; sha: string; size: number }[]
    >();
    const blobs = new Map<string, { content: string; size: number }>();
    let seq = 0;

    const sha40 = (input: string): string =>
      crypto.createHash("sha256").update(input).digest("hex").slice(0, 40);

    const isAncestor = (older: string, newer: string): boolean => {
      if (older === newer) return true;
      const seen = new Set<string>();
      const queue = [newer];
      while (queue.length > 0) {
        const cur = queue.pop()!;
        if (seen.has(cur)) continue;
        seen.add(cur);
        const c = commits.get(cur);
        if (!c) continue;
        for (const p of c.parents) {
          if (p === older) return true;
          queue.push(p);
        }
      }
      return false;
    };

    const server = http.createServer((req, res) => {
      const chunks: Buffer[] = [];
      req.on("data", (c: Buffer) => chunks.push(c));
      req.on("end", () => {
        const send = (status: number, body: unknown): void => {
          res.writeHead(status, { "content-type": "application/json" });
          res.end(JSON.stringify(body));
        };
        if (req.headers.authorization !== `Bearer ${secret}`) {
          send(401, { message: "Bad credentials" });
          return;
        }
        const prefix = "/repos/moonrockz/eventing-ts";
        const url = req.url ?? "/";
        if (!url.startsWith(prefix)) {
          send(404, { message: "Not Found" });
          return;
        }
        const sub = url.slice(prefix.length);
        const raw = Buffer.concat(chunks).toString("utf8");
        const method = req.method ?? "GET";

        if (method === "GET" && sub.startsWith("/git/ref/")) {
          const key = sub.slice("/git/ref/".length);
          const tip = refs.get(key);
          if (!tip) {
            send(404, { message: "Not Found" });
            return;
          }
          send(200, {
            ref: `refs/${key}`,
            object: { sha: tip, type: "commit" },
          });
          return;
        }
        if (method === "GET" && sub.startsWith("/git/commits/")) {
          const sha = sub.slice("/git/commits/".length);
          const c = commits.get(sha);
          if (!c) {
            send(404, { message: "Not Found" });
            return;
          }
          send(200, {
            sha,
            message: c.message,
            tree: { sha: c.tree },
            parents: c.parents.map((p) => ({ sha: p })),
          });
          return;
        }
        if (method === "GET" && sub.startsWith("/git/trees/")) {
          const sha = sub.slice("/git/trees/".length);
          const t = trees.get(sha);
          if (!t) {
            send(404, { message: "Not Found" });
            return;
          }
          send(200, { sha, tree: t, truncated: false });
          return;
        }
        if (method === "GET" && sub.startsWith("/git/blobs/")) {
          const sha = sub.slice("/git/blobs/".length);
          const b = blobs.get(sha);
          if (!b) {
            send(404, { message: "Not Found" });
            return;
          }
          send(200, {
            sha,
            size: b.size,
            encoding: "base64",
            content: Buffer.from(b.content, "utf8").toString("base64") + "\n",
          });
          return;
        }
        if (method === "GET" && sub.startsWith("/compare/")) {
          const [older, newer] = sub.slice("/compare/".length).split("...");
          if (!older || !newer || !commits.has(older) || !commits.has(newer)) {
            send(404, { message: "No common ancestor" });
            return;
          }
          const status =
            older === newer
              ? "identical"
              : isAncestor(older, newer)
                ? "ahead"
                : isAncestor(newer, older)
                  ? "behind"
                  : "diverged";
          send(200, { status });
          return;
        }
        if (method === "POST" && sub === "/git/trees") {
          const parsed = JSON.parse(raw) as {
            tree: { path: string; mode: string; type: string; content: string }[];
          };
          const entries = parsed.tree.map((e) => {
            const bytes = Buffer.from(e.content, "utf8");
            const sha = sha40(e.content);
            blobs.set(sha, { content: e.content, size: bytes.length });
            return {
              path: e.path,
              mode: e.mode,
              type: e.type,
              sha,
              size: bytes.length,
            };
          });
          seq += 1;
          const treeSha = sha40(`tree:${seq}`);
          trees.set(treeSha, entries);
          send(201, { sha: treeSha });
          return;
        }
        if (method === "POST" && sub === "/git/commits") {
          const parsed = JSON.parse(raw) as {
            tree: string;
            parents: string[];
            message: string;
          };
          seq += 1;
          const commitSha = sha40(`commit:${seq}:${parsed.tree}`);
          commits.set(commitSha, parsed);
          send(201, { sha: commitSha });
          return;
        }
        if (method === "POST" && sub === "/git/refs") {
          const parsed = JSON.parse(raw) as { ref: string; sha: string };
          const key = parsed.ref.replace(/^refs\//, "");
          if (refs.has(key)) {
            send(422, { message: "Reference already exists" });
            return;
          }
          refs.set(key, parsed.sha);
          send(201, { ref: parsed.ref, object: { sha: parsed.sha } });
          return;
        }
        if (method === "PATCH" && sub.startsWith("/git/refs/")) {
          const key = sub.slice("/git/refs/".length);
          const parsed = JSON.parse(raw) as { sha: string; force?: boolean };
          const cur = refs.get(key);
          if (!cur || (!parsed.force && !isAncestor(cur, parsed.sha))) {
            send(422, { message: "Update is not a fast forward" });
            return;
          }
          refs.set(key, parsed.sha);
          send(200, { ref: `refs/${key}`, object: { sha: parsed.sha } });
          return;
        }
        send(404, { message: "Not Found" });
      });
    });

    await new Promise<void>((resolve) =>
      server.listen(0, "127.0.0.1", () => resolve()),
    );
    const addr = server.address();
    assert.ok(addr && typeof addr === "object");
    const apiBaseUrl = `http://127.0.0.1:${addr.port}`;
    const qRoot = await fs.mkdtemp(path.join(os.tmpdir(), "eventing-ts-fileq-"));

    try {
      // 1. Validate smart constructors and token redaction.
      assert.equal(Result.isOk(GitHubOwner.parse("-bad")), false);
      assert.equal(Result.isOk(GitHubApiBase.parse("http://api.github.com")), false);
      const token = unwrap(GitHubToken.parse(secret));
      assert.equal(token.toString().includes(secret), false);
      assert.equal(JSON.stringify({ token }).includes(secret), false);

      // 2. Durable FileQueueStore via GitJournal.github survives reopen before sync.
      const branch = unwrap(Branch.parse("__mission-control__"));
      const queueDir = unwrap(QueueDir.parse(path.join(qRoot, "queue")));
      const github = {
        owner: unwrap(GitHubOwner.parse("moonrockz")),
        repo: unwrap(GitHubRepo.parse("eventing-ts")),
        token,
        apiBase: unwrap(GitHubApiBase.parse(apiBaseUrl)),
      };
      const stream = unwrap(StreamId.parse("deployments"));
      const batch1 = unwrap(
        Batch.create({
          id: unwrap(BatchId.parse("gh-1")),
          stream,
          base: Prefix.empty(),
          events: [
            JournalEvent.create({
              id: unwrap(EventId.parse("gh-e1")),
              payload: new TextEncoder().encode("deployed-v1"),
            }),
          ],
        }),
      );
      const nodeWriter1 = unwrap(
        GitJournal.github({ branch, github, queueDir }),
      );
      const qReceipt = unwrap(await nodeWriter1.append(batch1));
      assert.ok("queued" in qReceipt);

      // Reopen a fresh instance on the same queueDir without git CLI.
      const nodeWriter2 = unwrap(
        GitJournal.github({ branch, github, queueDir }),
      );
      assert.equal(unwrap(await nodeWriter2.pending()).length, 1);
      const synced1 = unwrap(await nodeWriter2.sync());
      assert.ok("confirmed" in synced1.outcome);
      assert.equal(synced1.revision.entries.length, 1);

      // 3. Edge/browser subpath @moonrockz/eventing-git/github reads & publishes over Web fetch.
      const edgeJournal = unwrap(
        GitHubJournal.open({
          branch: unwrap(EdgeBranch.parse("__mission-control__")),
          github: {
            owner: unwrap(EdgeGitHubOwner.parse("moonrockz")),
            repo: unwrap(EdgeGitHubRepo.parse("eventing-ts")),
            token: unwrap(EdgeGitHubToken.parse(secret)),
            apiBase: unwrap(EdgeGitHubApiBase.parse(apiBaseUrl)),
          },
        }),
      );
      const edgeSync1 = unwrap(await edgeJournal.sync());
      assert.equal(edgeSync1.revision.entries.length, 1);
      const tail1 = edgeSync1.revision.streams[0]?.tail;
      assert.ok(tail1);

      const batch2 = unwrap(
        EdgeBatch.create({
          id: unwrap(EdgeBatchId.parse("gh-2")),
          stream,
          base: tail1,
          events: [
            EdgeJournalEvent.create({
              id: unwrap(EventId.parse("gh-e2")),
              payload: new TextEncoder().encode("deployed-v2"),
            }),
          ],
        }),
      );
      unwrap(await edgeJournal.append(batch2));
      const edgeSync2 = unwrap(await edgeJournal.sync());
      assert.ok("confirmed" in edgeSync2.outcome);
      assert.equal(edgeSync2.revision.entries.length, 2);

      // 4. Unauthorized token returns typed commandFailed error without leaking token text.
      const badToken = unwrap(EdgeGitHubToken.parse("ghp_invalid_secret_xyz"));
      const unauth = unwrap(
        GitHubJournal.open({
          branch: unwrap(EdgeBranch.parse("__mission-control__")),
          github: {
            owner: unwrap(EdgeGitHubOwner.parse("moonrockz")),
            repo: unwrap(EdgeGitHubRepo.parse("eventing-ts")),
            token: badToken,
            apiBase: unwrap(EdgeGitHubApiBase.parse(apiBaseUrl)),
          },
        }),
      );
      const unauthRes = await unauth.sync();
      assert.equal(Result.isOk(unauthRes), false);
      if (!Result.isOk(unauthRes)) {
        assert.ok("commandFailed" in unauthRes.err);
        assert.equal(
          JSON.stringify(unauthRes.err).includes("ghp_invalid_secret_xyz"),
          false,
        );
      }

      // Sync nodeWriter2 so its durable QueueDir caches both published commits/blobs.
      const nodeSynced2 = unwrap(await nodeWriter2.sync());
      assert.equal(nodeSynced2.revision.entries.length, 2);
      const tail2 = nodeSynced2.revision.streams[0]?.tail;
      assert.ok(tail2);

      // 5. A lockfile owned by a live PID is NEVER reclaimed solely because of age.
      const queueFiles = await fs.readdir(path.join(qRoot, "queue"));
      const queueJsonName = queueFiles.find(
        (f) => f.startsWith("q-") && f.endsWith(".json"),
      );
      assert.ok(queueJsonName);
      const liveLockPath = path.join(
        qRoot,
        "queue",
        queueJsonName.replace(/\.json$/, ".lock"),
      );
      await fs.writeFile(
        liveLockPath,
        JSON.stringify({
          pid: process.pid,
          acquired_at_ms: 1,
          token: "live-writer-token",
        }),
        "utf8",
      );
      const batch3 = unwrap(
        Batch.create({
          id: unwrap(BatchId.parse("gh-3-offline")),
          stream,
          base: tail2,
          events: [
            JournalEvent.create({
              id: unwrap(EventId.parse("gh-e3")),
              payload: new TextEncoder().encode("deployed-v3-offline"),
            }),
          ],
        }),
      );
      const contended = await nodeWriter2.append(batch3);
      assert.equal(Result.isOk(contended), false);
      if (!Result.isOk(contended)) {
        assert.ok("localContention" in contended.err);
      }
      assert.equal(unwrap(await nodeWriter2.pending()).length, 0);
      await fs.rm(liveLockPath, { force: true });

      // 6. Mixed-runtime QueueDir marker ("os-flock") is rejected fail-closed on Node.js.
      const mixedDirPath = path.join(qRoot, "mixed-os-flock");
      await fs.mkdir(mixedDirPath, { recursive: true });
      await fs.writeFile(
        path.join(mixedDirPath, "queue-runtime.json"),
        JSON.stringify({ format: 1, lock_protocol: "os-flock" }),
        "utf8",
      );
      const mixedJournal = unwrap(
        GitJournal.github({
          branch,
          github,
          queueDir: unwrap(QueueDir.parse(mixedDirPath)),
        }),
      );
      const mixedRes = await mixedJournal.append(batch1);
      assert.equal(Result.isOk(mixedRes), false);
      if (!Result.isOk(mixedRes)) {
        assert.ok("invalidObject" in mixedRes.err);
      }
      assert.equal(unwrap(await mixedJournal.pending()).length, 0);

      // 7. Stop the HTTP server completely and verify BOTH durable reopen and Edge subpath
      // continue serving published(), pending(), preview(), and append() 100% offline.
      server.closeAllConnections();
      await new Promise<void>((resolve) => server.close(() => resolve()));

      const edgeOfflinePub = unwrap(await edgeJournal.published());
      assert.equal(edgeOfflinePub.entries.length, 2);
      assert.equal(unwrap(await edgeJournal.preview(stream)).length, 2);
      const edgeBatch3 = unwrap(
        EdgeBatch.create({
          id: unwrap(EdgeBatchId.parse("gh-3-edge-offline")),
          stream,
          base: tail2,
          events: [
            EdgeJournalEvent.create({
              id: unwrap(EventId.parse("gh-e3-edge")),
              payload: new TextEncoder().encode("edge-offline"),
            }),
          ],
        }),
      );
      const edgeOfflineAppend = unwrap(await edgeJournal.append(edgeBatch3));
      assert.ok("queued" in edgeOfflineAppend);
      assert.equal(unwrap(await edgeJournal.preview(stream)).length, 3);

      const nodeReopenedOffline = unwrap(
        GitJournal.github({ branch, github, queueDir }),
      );
      const nodeOfflinePub = unwrap(await nodeReopenedOffline.published());
      assert.equal(nodeOfflinePub.entries.length, 2);
      assert.equal(unwrap(await nodeReopenedOffline.pending()).length, 0);
      assert.equal(unwrap(await nodeReopenedOffline.preview(stream)).length, 2);
      const nodeOfflineAppend = unwrap(await nodeReopenedOffline.append(batch3));
      assert.ok("queued" in nodeOfflineAppend);
      assert.equal(unwrap(await nodeReopenedOffline.pending()).length, 1);
      assert.equal(unwrap(await nodeReopenedOffline.preview(stream)).length, 3);

      // Unused helper assertion to verify EdgePrefix works on the subpath.
      assert.equal(EdgePrefix.empty().version, null);
    } finally {
      if (server.listening) {
        server.closeAllConnections();
        await new Promise<void>((resolve) => server.close(() => resolve()));
      }
      await fs.rm(qRoot, { recursive: true, force: true });
    }
  });
});
