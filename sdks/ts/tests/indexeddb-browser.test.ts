import assert from "node:assert/strict";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { readFile } from "node:fs/promises";
import { resolve, extname } from "node:path";
import { describe, it } from "node:test";
import { chromium } from "playwright";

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
      "@moonrockz/eventing/memory": "/packages/eventing/dist/memory/index.js",
      "@moonrockz/eventing/testing": "/packages/eventing/dist/testing/index.js",
      "@moonrockz/eventing-indexeddb": "/packages/eventing-indexeddb/dist/index.js",
      "@moonrockz/eventing-indexeddb/bridge": "/packages/eventing-indexeddb/dist/bridge/index.js"
    }
  }
  </script>
</head>
<body>
  <script type="module">
    import * as eventing from "@moonrockz/eventing";
    import * as idb from "@moonrockz/eventing-indexeddb";
    window.__eventing = eventing;
    window.__idb = idb;
    window.__ready = true;
  </script>
</body>
</html>`;

async function handleRequest(req: IncomingMessage, res: ServerResponse) {
  const url = (req.url ?? "/").split("?")[0]!;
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
  res.writeHead(404);
  res.end("not found");
}

describe("@moonrockz/eventing-indexeddb (real Chromium Playwright)", () => {
  it("runs sequential inline projections, binary immutability, and two-tab BroadcastChannel sync", async () => {
    const server = createServer((req, res) => {
      void handleRequest(req, res);
    });
    await new Promise<void>((resolveListen) =>
      server.listen(0, "127.0.0.1", resolveListen),
    );
    const address = server.address();
    assert.ok(address !== null && typeof address === "object");
    const baseUrl = `http://127.0.0.1:${address.port}/`;

    const browser = await chromium.launch({ headless: true });
    try {
      const context = await browser.newContext();
      const tabA = await context.newPage();
      const tabB = await context.newPage();
      const pageErrors: string[] = [];
      tabA.on("pageerror", (e) => pageErrors.push(`tabA: ${e.message}`));
      tabB.on("pageerror", (e) => pageErrors.push(`tabB: ${e.message}`));

      await Promise.all([tabA.goto(baseUrl), tabB.goto(baseUrl)]);
      await tabA.waitForFunction(() => (globalThis as unknown as { __ready?: boolean }).__ready === true);
      await tabB.waitForFunction(() => (globalThis as unknown as { __ready?: boolean }).__ready === true);

      const dbName = `ts-browser-e2e-${Date.now()}`;
      const channelName = `ts-browser-bc-${Date.now()}`;

      // Open store in Tab B and listen for BroadcastChannel commit notifications
      await tabB.evaluate(
        async ({ dbName, channelName }) => {
          const w = globalThis as unknown as Record<string, any>;
          const ev = w.__eventing;
          const idb = w.__idb;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const projStore = unwrap(idb.ObjectStoreName.parse("totals"));
          const cfg = unwrap(
            idb.IndexedDbConfig.create({
              database: unwrap(idb.IndexedDbName.parse(dbName)),
              projectionStores: [idb.ProjectionStoreSpec.create(projStore)],
              broadcastChannel: unwrap(
                idb.BroadcastChannelName.parse(channelName),
              ),
            }),
          );
          const store = unwrap(await idb.IndexedDbStore.open(cfg));
          w.__receivedNotes = [];
          w.__sub = store.subscribe((note: any) => {
            w.__receivedNotes.push({
              streamId: note.streamId,
              firstPosition: note.firstPosition.toString(),
              lastPosition: note.lastPosition.toString(),
              streamVersion: note.streamVersion.toString(),
            });
          });
          w.__storeB = store;
        },
        { dbName, channelName },
      );

      // Tab A appends a binary event with sequential inline projections (B observes A)
      const tabAResult = await tabA.evaluate(
        async ({ dbName, channelName }) => {
          const w = globalThis as unknown as Record<string, any>;
          const ev = w.__eventing;
          const idb = w.__idb;
          const unwrap = (r: any) => {
            if ("err" in r) throw new Error(JSON.stringify(r.err));
            return r.ok;
          };
          const projStore = unwrap(idb.ObjectStoreName.parse("totals"));
          const cfg = unwrap(
            idb.IndexedDbConfig.create({
              database: unwrap(idb.IndexedDbName.parse(dbName)),
              projectionStores: [idb.ProjectionStoreSpec.create(projStore)],
              broadcastChannel: unwrap(
                idb.BroadcastChannelName.parse(channelName),
              ),
            }),
          );
          const base = unwrap(await idb.IndexedDbStore.open(cfg));
          const store = base
            .withInlineProjection({
              project: (events: any[]) => {
                const v = unwrap(idb.IdbProjectionValue.json({ count: 5 }));
                return ev.Result.ok([
                  idb.IdbProjectionOp.put(projStore, events[0].streamId, v),
                ]);
              },
            })
            .withInlineProjection({
              keysToRead: (events: any[]) => [
                idb.IdbProjectionKey.create(projStore, events[0].streamId),
              ],
              project: (events: any[], snap: any) => {
                const seen = snap.get(
                  idb.IdbProjectionKey.create(projStore, events[0].streamId),
                );
                const next = unwrap(
                  idb.IdbProjectionValue.json({
                    count: (seen?.json?.count ?? 0) + 7,
                  }),
                );
                return ev.Result.ok([
                  idb.IdbProjectionOp.put(projStore, events[0].streamId, next),
                ]);
              },
            });

          const backing = new Uint8Array([9, 1, 2, 3, 9]);
          const slice = backing.subarray(1, 4);
          const ct = unwrap(ev.ContentType.parse("application/octet-stream"));
          const payload = ev.Payload.binary(slice, ct);
          slice[0] = 99;

          const streamId = unwrap(ev.StreamId.parse("browser-s1"));
          unwrap(
            await store
              .eventStore()
              .append(streamId, ev.ExpectedVersion.noStream(), [
                ev.ProposedEvent.create({
                  eventId: unwrap(ev.EventId.parse("browser-e1")),
                  eventType: unwrap(ev.EventType.parse("BinaryAdded")),
                  payload,
                }),
              ]),
          );
          const readBack = unwrap(
            await store.eventStore().readStream(streamId),
          );
          const bytes = Array.from(readBack[0].data.binary.toBytes());
          const proj = unwrap(await store.readProjection(projStore, streamId));

          // Verify throwing and async/thenable inline projection callbacks abort cleanly in real Chromium
          const throwingStore = base.withInlineProjection({
            project: () => {
              throw new Error("chromium-boom");
            },
          });
          const throwRes = await throwingStore
            .eventStore()
            .append(
              unwrap(ev.StreamId.parse("browser-s-throw")),
              ev.ExpectedVersion.noStream(),
              [
                ev.ProposedEvent.create({
                  eventId: unwrap(ev.EventId.parse("browser-e-throw")),
                  eventType: unwrap(ev.EventType.parse("Boom")),
                  payload: unwrap(ev.Payload.json({ x: 1 })),
                }),
              ],
            );

          const asyncStore = base.withInlineProjection({
            project: () => Promise.resolve(ev.Result.ok([])),
          });
          const asyncRes = await asyncStore
            .eventStore()
            .append(
              unwrap(ev.StreamId.parse("browser-s-async")),
              ev.ExpectedVersion.noStream(),
              [
                ev.ProposedEvent.create({
                  eventId: unwrap(ev.EventId.parse("browser-e-async")),
                  eventType: unwrap(ev.EventType.parse("AsyncBoom")),
                  payload: unwrap(ev.Payload.json({ x: 2 })),
                }),
              ],
            );

          // Store remains usable after both aborts
          const postVersion = unwrap(
            await base.eventStore().streamVersion(streamId),
          );
          store.close();
          return {
            bytes,
            proj: proj.json,
            throwReason: throwRes?.err?.storageError?.reason ?? "",
            asyncReason: asyncRes?.err?.storageError?.reason ?? "",
            postVersion: postVersion?.toString() ?? "",
          };
        },
        { dbName, channelName },
      );

      assert.deepEqual(tabAResult.bytes, [1, 2, 3]);
      assert.deepEqual(tabAResult.proj, { count: 12 });
      assert.match(tabAResult.throwReason, /chromium-boom/);
      assert.match(tabAResult.asyncReason, /thenable|Promise/i);
      assert.equal(tabAResult.postVersion, "1");

      // Wait for Tab B to receive BroadcastChannel notification
      await tabB.waitForFunction(
        () =>
          ((globalThis as unknown as { __receivedNotes?: unknown[] })
            .__receivedNotes?.length ?? 0) >= 1,
        undefined,
        { timeout: 5000 },
      );
      const notes = await tabB.evaluate(() => {
        const w = globalThis as unknown as Record<string, any>;
        w.__sub.unsubscribe();
        w.__storeB.close();
        return w.__receivedNotes;
      });
      assert.equal(notes.length, 1);
      assert.equal(notes[0].streamId, "browser-s1");
      assert.equal(notes[0].firstPosition, "1");
      assert.equal(notes[0].lastPosition, "1");
      assert.equal(notes[0].streamVersion, "1");
      assert.deepEqual(pageErrors, []);
    } finally {
      await browser.close();
      server.close();
    }
  });
});
