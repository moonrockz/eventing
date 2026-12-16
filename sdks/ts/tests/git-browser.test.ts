import assert from "node:assert/strict";
import crypto from "node:crypto";
import {
  createServer,
  type IncomingMessage,
  type ServerResponse,
} from "node:http";
import { readFile } from "node:fs/promises";
import { extname, resolve } from "node:path";
import { describe, it } from "node:test";
import { IDBFactory, IDBKeyRange } from "fake-indexeddb";
import { chromium } from "playwright";
import { EventId, Result, StreamId } from "@moonrockz/eventing";
import {
  Batch,
  BatchId,
  Branch,
  BrowserChannelName,
  BrowserDbName,
  BrowserGitJournal,
  BrowserIdbEnv,
  GitHubApiBase,
  GitHubOwner,
  GitHubRepo,
  GitHubToken,
  JournalEvent,
  Prefix,
} from "@moonrockz/eventing-git/browser";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isOk(res)) return res.ok;
  throw new Error(`Unexpected Err: ${JSON.stringify(res.err)}`);
}

const PACKAGES_ROOT = resolve(
  new URL("../../packages", import.meta.url).pathname,
);

const HARNESS_HTML = `<!doctype html>
<html>
<head>
  <meta charset="utf-8" />
  <script type="importmap">
  {
    "imports": {
      "@moonrockz/eventing": "/packages/eventing/dist/index.js",
      "@moonrockz/eventing/bridge": "/packages/eventing/dist/bridge/index.js",
      "@moonrockz/eventing-git/browser": "/packages/eventing-git/dist/browser/index.js",
      "@moonrockz/eventing-git/browser/bridge": "/packages/eventing-git/dist/browser/bridge/index.js"
    }
  }
  </script>
</head>
<body>
  <script type="module">
    import * as eventing from "@moonrockz/eventing";
    import * as gitBrowser from "@moonrockz/eventing-git/browser";
    window.__eventing = eventing;
    window.__gitBrowser = gitBrowser;
    window.__ready = true;
  </script>
</body>
</html>`;

describe("@moonrockz/eventing-git/browser", () => {
  it("validates browser smart constructors, rejects unavailable env, and handles close lifecycle with fake-indexeddb", async () => {
    assert.equal(Result.isOk(BrowserDbName.parse("")), false);
    assert.equal(Result.isOk(BrowserDbName.parse("   ")), false);
    assert.equal(Result.isOk(BrowserDbName.parse("a".repeat(129))), false);
    assert.equal(Result.isOk(BrowserChannelName.parse("bad\nname")), false);

    const token = unwrap(GitHubToken.parse("ghp_browser_unit_secret_99"));
    assert.equal(token.toString().includes("ghp_browser_unit_secret_99"), false);

    const branch = unwrap(Branch.parse("__mission-control__"));
    const database = unwrap(BrowserDbName.parse("unit-browser-db"));
    const github = {
      owner: unwrap(GitHubOwner.parse("moonrockz")),
      repo: unwrap(GitHubRepo.parse("eventing-browser")),
      token,
      apiBase: unwrap(GitHubApiBase.parse("http://127.0.0.1:9")),
    };

    const unavailRes = await BrowserGitJournal.open({
      branch,
      database,
      github,
      env: BrowserIdbEnv.unavailable(),
    });
    assert.equal(Result.isOk(unavailRes), false);
    if (!Result.isOk(unavailRes)) {
      assert.ok("unavailable" in unavailRes.err);
      assert.equal(
        JSON.stringify(unavailRes.err).includes("ghp_browser_unit_secret_99"),
        false,
      );
    }

    const customEnv = BrowserIdbEnv.custom({
      indexedDB: new IDBFactory(),
      IDBKeyRange,
    });
    const journal = unwrap(
      await BrowserGitJournal.open({
        branch,
        database,
        github,
        broadcastChannel: unwrap(BrowserChannelName.parse("unit-browser-bc")),
        env: customEnv,
      }),
    );
    assert.equal(journal.isClosed(), false);

    // Throwing subscriber must never break subsequent operations.
    const unsub = unwrap(
      journal.subscribe(() => {
        throw new Error("subscriber boom");
      }),
    );
    const stream = unwrap(StreamId.parse("unit-stream"));
    const batch = unwrap(
      Batch.create({
        id: unwrap(BatchId.parse("u-1")),
        stream,
        base: Prefix.empty(),
        events: [
          JournalEvent.create({
            id: unwrap(EventId.parse("ue-1")),
            payload: new TextEncoder().encode("offline-unit"),
          }),
        ],
      }),
    );
    const receipt = unwrap(await journal.append(batch));
    assert.ok("queued" in receipt);
    assert.equal(unwrap(await journal.pending()).length, 1);

    unsub();
    journal.close();
    assert.equal(journal.isClosed(), true);
    const afterClose = await journal.pending();
    assert.equal(Result.isOk(afterClose), false);
  });

  it("persists offline batches across reload, syncs over browser fetch, notifies Tab B via BroadcastChannel, and works offline after reload in real Chromium", async () => {
    const secret = "ghp_chromium_browser_secret_42";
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
    let offlineMode = false;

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

    const handleHttp = async (
      req: IncomingMessage,
      res: ServerResponse,
    ): Promise<void> => {
      const url = (req.url ?? "/").split("?")[0]!;
      const method = req.method ?? "GET";

      if (url === "/" || url === "/index.html") {
        res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
        res.end(HARNESS_HTML);
        return;
      }
      if (url.startsWith("/packages/")) {
        const rel = url.slice("/packages/".length);
        const full = resolve(PACKAGES_ROOT, rel);
        if (!full.startsWith(PACKAGES_ROOT)) {
          res.writeHead(403);
          res.end("forbidden");
          return;
        }
        try {
          const content = await readFile(full);
          const ct =
            extname(full) === ".js"
              ? "text/javascript; charset=utf-8"
              : "application/octet-stream";
          res.writeHead(200, { "content-type": ct });
          res.end(content);
          return;
        } catch {
          res.writeHead(404);
          res.end("not found");
          return;
        }
      }

      // Mock GitHub Git Data REST API with browser CORS support.
      const corsHeaders = {
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "GET, POST, PATCH, OPTIONS",
        "access-control-allow-headers":
          "Accept, Authorization, Content-Type, X-GitHub-Api-Version, User-Agent",
      };
      if (method === "OPTIONS") {
        res.writeHead(204, corsHeaders);
        res.end();
        return;
      }

      const chunks: Buffer[] = [];
      for await (const chunk of req) {
        chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
      }
      const raw = Buffer.concat(chunks).toString("utf8");
      const send = (status: number, body: unknown): void => {
        res.writeHead(status, {
          ...corsHeaders,
          "content-type": "application/json",
        });
        res.end(JSON.stringify(body));
      };

      if (offlineMode) {
        send(503, { message: "Service Unavailable (simulated offline)" });
        return;
      }
      if (req.headers.authorization !== `Bearer ${secret}`) {
        send(401, { message: "Bad credentials" });
        return;
      }
      const prefix = "/repos/moonrockz/eventing-browser";
      if (!url.startsWith(prefix)) {
        send(404, { message: "Not Found" });
        return;
      }
      const sub = url.slice(prefix.length);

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
    };

    const server = createServer((req, res) => {
      void handleHttp(req, res);
    });
    await new Promise<void>((resolveListen) =>
      server.listen(0, "127.0.0.1", resolveListen),
    );
    const addr = server.address();
    assert.ok(addr && typeof addr === "object");
    const baseUrl = `http://127.0.0.1:${addr.port}`;

    const browser = await chromium.launch({ headless: true });
    try {
      const context = await browser.newContext();
      const tabA = await context.newPage();
      const tabB = await context.newPage();
      const pageErrors: string[] = [];
      tabA.on("pageerror", (e) => pageErrors.push(`tabA: ${e.message}`));
      tabB.on("pageerror", (e) => pageErrors.push(`tabB: ${e.message}`));

      await Promise.all([tabA.goto(`${baseUrl}/`), tabB.goto(`${baseUrl}/`)]);
      await tabA.waitForFunction(
        () => (globalThis as unknown as { __ready?: boolean }).__ready === true,
      );
      await tabB.waitForFunction(
        () => (globalThis as unknown as { __ready?: boolean }).__ready === true,
      );

      const dbName = `git-browser-e2e-${Date.now()}`;
      const channelName = `git-browser-bc-${Date.now()}`;

      // 1. Open Tab B and subscribe to BroadcastChannel queue notifications.
      await tabB.evaluate(
        async ({ dbName, channelName, baseUrl, secret }) => {
          const w = globalThis as unknown as Record<string, any>;
          const gb = w.__gitBrowser;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const journal = unwrap(
            await gb.BrowserGitJournal.open({
              branch: unwrap(gb.Branch.parse("__mission-control__")),
              database: unwrap(gb.BrowserDbName.parse(dbName)),
              broadcastChannel: unwrap(gb.BrowserChannelName.parse(channelName)),
              github: {
                owner: unwrap(gb.GitHubOwner.parse("moonrockz")),
                repo: unwrap(gb.GitHubRepo.parse("eventing-browser")),
                token: unwrap(gb.GitHubToken.parse(secret)),
                apiBase: unwrap(gb.GitHubApiBase.parse(baseUrl)),
              },
            }),
          );
          const received: any[] = [];
          const unsub = unwrap(
            journal.subscribe((n: any) => {
              received.push({
                database: n.database,
                branch: n.branch,
                published: n.published,
                version: n.version.toString(),
              });
            }),
          );
          w.__tabBJournal = journal;
          w.__tabBReceived = received;
          w.__tabBUnsub = unsub;
        },
        { dbName, channelName, baseUrl, secret },
      );

      // 2. Tab A appends offline -> persists in IndexedDB -> Tab B receives notification.
      const appendRes = await tabA.evaluate(
        async ({ dbName, channelName, baseUrl, secret }) => {
          const w = globalThis as unknown as Record<string, any>;
          const ev = w.__eventing;
          const gb = w.__gitBrowser;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const journal = unwrap(
            await gb.BrowserGitJournal.open({
              branch: unwrap(gb.Branch.parse("__mission-control__")),
              database: unwrap(gb.BrowserDbName.parse(dbName)),
              broadcastChannel: unwrap(gb.BrowserChannelName.parse(channelName)),
              github: {
                owner: unwrap(gb.GitHubOwner.parse("moonrockz")),
                repo: unwrap(gb.GitHubRepo.parse("eventing-browser")),
                token: unwrap(gb.GitHubToken.parse(secret)),
                apiBase: unwrap(gb.GitHubApiBase.parse(baseUrl)),
              },
            }),
          );
          const stream = unwrap(ev.StreamId.parse("browser-orders"));
          const batch1 = unwrap(
            gb.Batch.create({
              id: unwrap(gb.BatchId.parse("chr-1")),
              stream,
              base: gb.Prefix.empty(),
              events: [
                gb.JournalEvent.create({
                  id: unwrap(ev.EventId.parse("chr-e1")),
                  payload: new TextEncoder().encode("chromium-offline-1"),
                }),
              ],
            }),
          );
          const receipt = unwrap(await journal.append(batch1));
          const pendingCount = unwrap(await journal.pending()).length;
          journal.close();
          return { queued: "queued" in receipt, pendingCount };
        },
        { dbName, channelName, baseUrl, secret },
      );
      assert.equal(appendRes.queued, true);
      assert.equal(appendRes.pendingCount, 1);

      await tabB.waitForFunction(
        () =>
          ((globalThis as unknown as Record<string, any>).__tabBReceived ?? [])
            .length >= 1,
      );
      const tabBNotif1 = await tabB.evaluate(async () => {
        const w = globalThis as unknown as Record<string, any>;
        const pending = w.__tabBJournal.pending();
        const resolved = await pending;
        return {
          received: w.__tabBReceived,
          pendingCount: "ok" in resolved ? resolved.ok.length : -1,
        };
      });
      assert.equal(tabBNotif1.received[0].version, "1");
      assert.equal(tabBNotif1.received[0].published, null);
      assert.equal(tabBNotif1.pendingCount, 1);

      // 3. Reload Tab A: pending batch survives page reload and syncs over browser fetch!
      await tabA.reload();
      await tabA.waitForFunction(
        () => (globalThis as unknown as { __ready?: boolean }).__ready === true,
      );
      const sync1Res = await tabA.evaluate(
        async ({ dbName, channelName, baseUrl, secret }) => {
          const w = globalThis as unknown as Record<string, any>;
          const gb = w.__gitBrowser;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const journal = unwrap(
            await gb.BrowserGitJournal.open({
              branch: unwrap(gb.Branch.parse("__mission-control__")),
              database: unwrap(gb.BrowserDbName.parse(dbName)),
              broadcastChannel: unwrap(gb.BrowserChannelName.parse(channelName)),
              github: {
                owner: unwrap(gb.GitHubOwner.parse("moonrockz")),
                repo: unwrap(gb.GitHubRepo.parse("eventing-browser")),
                token: unwrap(gb.GitHubToken.parse(secret)),
                apiBase: unwrap(gb.GitHubApiBase.parse(baseUrl)),
              },
            }),
          );
          const pendingBefore = unwrap(await journal.pending()).length;
          const synced = unwrap(await journal.sync());
          journal.close();
          return {
            pendingBefore,
            confirmed: "confirmed" in synced.outcome,
            commitId: synced.revision.commitId,
            entryCount: synced.revision.entries.length,
          };
        },
        { dbName, channelName, baseUrl, secret },
      );
      assert.equal(sync1Res.pendingBefore, 1);
      assert.equal(sync1Res.confirmed, true);
      assert.ok(typeof sync1Res.commitId === "string");
      assert.equal(sync1Res.entryCount, 1);

      // Tab B receives the sync adoption notification with the published commitId.
      await tabB.waitForFunction(
        () =>
          ((globalThis as unknown as Record<string, any>).__tabBReceived ?? [])
            .length >= 2,
      );
      const tabBNotif2 = await tabB.evaluate(() => {
        const w = globalThis as unknown as Record<string, any>;
        return w.__tabBReceived[1];
      });
      assert.equal(tabBNotif2.published, sync1Res.commitId);

      // 4. Take GitHub API offline (503), reload Tab A, and verify published/pending/preview/append
      // all succeed 100% offline from IndexedDB verified-object cache!
      offlineMode = true;
      await tabA.reload();
      await tabA.waitForFunction(
        () => (globalThis as unknown as { __ready?: boolean }).__ready === true,
      );
      const offlineRes = await tabA.evaluate(
        async ({ dbName, channelName, baseUrl, secret }) => {
          const w = globalThis as unknown as Record<string, any>;
          const ev = w.__eventing;
          const gb = w.__gitBrowser;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const journal = unwrap(
            await gb.BrowserGitJournal.open({
              branch: unwrap(gb.Branch.parse("__mission-control__")),
              database: unwrap(gb.BrowserDbName.parse(dbName)),
              broadcastChannel: unwrap(gb.BrowserChannelName.parse(channelName)),
              github: {
                owner: unwrap(gb.GitHubOwner.parse("moonrockz")),
                repo: unwrap(gb.GitHubRepo.parse("eventing-browser")),
                token: unwrap(gb.GitHubToken.parse(secret)),
                apiBase: unwrap(gb.GitHubApiBase.parse(baseUrl)),
              },
            }),
          );
          const stream = unwrap(ev.StreamId.parse("browser-orders"));
          const pub = unwrap(await journal.published());
          const pendingBefore = unwrap(await journal.pending()).length;
          const previewBefore = unwrap(await journal.preview(stream)).length;
          const tail = pub.streams[0].tail;
          const batch2 = unwrap(
            gb.Batch.create({
              id: unwrap(gb.BatchId.parse("chr-2-offline")),
              stream,
              base: tail,
              events: [
                gb.JournalEvent.create({
                  id: unwrap(ev.EventId.parse("chr-e2")),
                  payload: new TextEncoder().encode("chromium-offline-2"),
                }),
              ],
            }),
          );
          const rec2 = unwrap(await journal.append(batch2));
          const previewAfter = unwrap(await journal.preview(stream)).length;
          w.__tabAOfflineJournal = journal;
          return {
            commitId: pub.commitId,
            pendingBefore,
            previewBefore,
            queued: "queued" in rec2,
            previewAfter,
          };
        },
        { dbName, channelName, baseUrl, secret },
      );
      assert.equal(offlineRes.commitId, sync1Res.commitId);
      assert.equal(offlineRes.pendingBefore, 0);
      assert.equal(offlineRes.previewBefore, 1);
      assert.equal(offlineRes.queued, true);
      assert.equal(offlineRes.previewAfter, 2);

      // 5. Restore GitHub API and sync the offline batch cleanly.
      offlineMode = false;
      const sync2Res = await tabA.evaluate(async () => {
        const w = globalThis as unknown as Record<string, any>;
        const unwrap = (r: any) => {
          if ("err" in r) throw new Error(JSON.stringify(r.err));
          return r.ok;
        };
        const synced = unwrap(await w.__tabAOfflineJournal.sync());
        w.__tabAOfflineJournal.close();
        return {
          confirmed: "confirmed" in synced.outcome,
          entryCount: synced.revision.entries.length,
        };
      });
      assert.equal(sync2Res.confirmed, true);
      assert.equal(sync2Res.entryCount, 2);

      await tabB.evaluate(() => {
        const w = globalThis as unknown as Record<string, any>;
        w.__tabBUnsub();
        w.__tabBJournal.close();
      });
      assert.deepEqual(pageErrors, []);
    } finally {
      await browser.close();
      server.closeAllConnections();
      await new Promise<void>((resolveClose) =>
        server.close(() => resolveClose()),
      );
    }
  });
});
