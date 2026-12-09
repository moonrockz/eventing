import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const bundlePath = process.argv[2];
if (!bundlePath || !fs.existsSync(bundlePath)) {
  console.error(`Usage: node run-playwright.mjs <path-to-harness.js> (got: ${bundlePath || "<missing>"})`);
  process.exit(1);
}

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const playwrightEntry = path.join(repoRoot, "apps/site/node_modules/playwright/index.mjs");
const playwrightCjs = path.join(repoRoot, "apps/site/node_modules/playwright/index.js");
const pwPath = fs.existsSync(playwrightEntry) ? playwrightEntry : playwrightCjs;
if (!fs.existsSync(pwPath)) {
  console.error(`Playwright not found in apps/site/node_modules/playwright; run bun install in apps/site first.`);
  process.exit(1);
}

const { chromium } = await import(pathToFileURL(pwPath).href);
const bundleCode = fs.readFileSync(bundlePath, "utf8");

const htmlPage = `<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>eventing-indexeddb browser test</title></head>
<body>
  <div id="status">loading</div>
  <script type="module">
    try {
      await import("/harness.js");
      document.getElementById("status").textContent = globalThis.__harnessReady ? "ready" : "missing-harness";
    } catch (e) {
      globalThis.__harnessError = String(e && e.stack ? e.stack : e);
      document.getElementById("status").textContent = "error";
    }
  </script>
</body>
</html>`;

const server = http.createServer((req, res) => {
  if (req.url === "/harness.js") {
    res.writeHead(200, { "Content-Type": "application/javascript; charset=utf-8" });
    res.end(bundleCode);
    return;
  }
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
  res.end(htmlPage);
});

await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const addr = server.address();
const origin = `http://127.0.0.1:${addr.port}`;

function assert(cond, message) {
  if (!cond) {
    throw new Error(`Assertion failed: ${message}`);
  }
}

async function waitHarnessReady(page, label) {
  await page.waitForFunction(() => globalThis.__harnessReady === true || !!globalThis.__harnessError, {
    timeout: 15000,
  });
  const err = await page.evaluate(() => globalThis.__harnessError || null);
  if (err) {
    throw new Error(`${label} failed to load harness ESM bundle: ${err}`);
  }
}

let browser;
try {
  browser = await chromium.launch({ headless: true });
  const context = await browser.newContext();
  const pageA = await context.newPage();
  const pageB = await context.newPage();

  const consoleErrors = [];
  for (const [label, page] of [["pageA", pageA], ["pageB", pageB]]) {
    page.on("console", (msg) => {
      if (msg.type() === "error") {
        consoleErrors.push(`${label} console.error: ${msg.text()}`);
      }
    });
    page.on("pageerror", (err) => {
      consoleErrors.push(`${label} pageerror: ${String(err)}`);
    });
  }

  await pageA.goto(origin, { waitUntil: "load" });
  await pageB.goto(origin, { waitUntil: "load" });
  await waitHarnessReady(pageA, "pageA");
  await waitHarnessReady(pageB, "pageB");

  const dbName = `eventing-chromium-e2e-${Date.now()}`;
  const channelName = `eventing-chromium-sync-${Date.now()}`;

  // 1. Start subscriber in Tab B
  const bStartRaw = await pageB.evaluate(
    ([db, ch]) => globalThis.__eventingHarness.startPhaseBSubscriber(db, ch),
    [dbName, channelName],
  );
  const bStart = JSON.parse(bStartRaw);
  assert(bStart.ok === true, `Tab B subscriber open failed: ${bStartRaw}`);
  assert(bStart.broadcast_available === true, `Tab B expected BroadcastChannel available: ${bStartRaw}`);

  // 2. Commit JSON + Binary events, sequential inline projections, and rollback check in Tab A
  const aWriteRaw = await pageA.evaluate(
    ([db, ch]) => globalThis.__eventingHarness.runPhaseAWrite(db, ch),
    [dbName, channelName],
  );
  const aWrite = JSON.parse(aWriteRaw);
  assert(aWrite.ok === true, `Tab A write failed: ${aWriteRaw}`);
  assert(aWrite.broadcast_available === true, `Tab A expected BroadcastChannel available: ${aWriteRaw}`);
  assert(aWrite.same_tab_count === 1, `Tab A expected 1 same-tab notification: ${aWriteRaw}`);
  assert(aWrite.rollback_caught === true, `Tab A expected projection B cap error: ${aWriteRaw}`);
  assert(aWrite.version_after_rollback === 2, `Tab A expected version 2 after rollback: ${aWriteRaw}`);
  assert(aWrite.balance_ok === true, `Tab A balance projection mismatch: ${aWriteRaw}`);
  assert(aWrite.summary_ok === true, `Tab A summary projection mismatch: ${aWriteRaw}`);

  // 3. Verify Tab B received cross-tab BroadcastChannel notification from Tab A
  let notifications = [];
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline) {
    const raw = await pageB.evaluate(() => globalThis.__eventingHarness.readPhaseBNotifications());
    const parsed = JSON.parse(raw);
    assert(parsed.ok === true, `Tab B read notifications failed: ${raw}`);
    notifications = parsed.notifications;
    if (notifications.length >= 1) break;
    await new Promise((r) => setTimeout(r, 50));
  }
  assert(
    notifications.length === 1,
    `Tab B expected exactly 1 cross-tab BroadcastChannel notification, got ${JSON.stringify(notifications)}`,
  );
  assert(notifications[0].database === dbName, `Wrong notification database: ${JSON.stringify(notifications[0])}`);
  assert(notifications[0].stream_id === "acct-e2e", `Wrong stream_id: ${JSON.stringify(notifications[0])}`);
  assert(notifications[0].first_position === "1", `Wrong first_position: ${JSON.stringify(notifications[0])}`);
  assert(notifications[0].last_position === "2", `Wrong last_position: ${JSON.stringify(notifications[0])}`);
  assert(notifications[0].stream_version === "2", `Wrong stream_version: ${JSON.stringify(notifications[0])}`);

  // 4. Genuine concurrent cross-tab Promise.all race at Exact(2): exactly one wins, one gets ConcurrencyConflict
  const [raceARaw, raceBRaw] = await Promise.all([
    pageA.evaluate(
      ([db, ch]) => globalThis.__eventingHarness.runConcurrentRaceAppend(db, ch, "br-race-A", "A"),
      [dbName, channelName],
    ),
    pageB.evaluate(
      ([db, ch]) => globalThis.__eventingHarness.runConcurrentRaceAppend(db, ch, "br-race-B", "B"),
      [dbName, channelName],
    ),
  ]);
  const raceA = JSON.parse(raceARaw);
  const raceB = JSON.parse(raceBRaw);
  assert(raceA.ok === true && raceB.ok === true, `Concurrent race error: A=${raceARaw}, B=${raceBRaw}`);
  const outcomes = [raceA.outcome, raceB.outcome].sort();
  assert(
    outcomes[0] === "conflict" && outcomes[1] === "won",
    `Expected exactly one winner and one ConcurrencyConflict in Promise.all race, got A=${raceARaw}, B=${raceBRaw}`,
  );

  // 5. Full reload of Tab A and verify native Chromium IndexedDB durability
  await pageA.reload({ waitUntil: "load" });
  await waitHarnessReady(pageA, "pageA-reloaded");
  const aVerifyRaw = await pageA.evaluate(
    ([db, ch]) => globalThis.__eventingHarness.runPhaseAVerifyAfterReload(db, ch),
    [dbName, channelName],
  );
  const aVerify = JSON.parse(aVerifyRaw);
  assert(aVerify.ok === true, `Tab A post-reload verify failed: ${aVerifyRaw}`);
  assert(aVerify.event_count === 3, `Expected 3 durable events after reload: ${aVerifyRaw}`);
  assert(aVerify.binary_ok === true, `Binary payload bytes corrupted after reload: ${aVerifyRaw}`);
  assert(aVerify.meta_ok === true, `EventMetadata corrupted after reload: ${aVerifyRaw}`);
  assert(aVerify.tab_b_event_ok === true, `Winning cross-tab race event missing after reload: ${aVerifyRaw}`);
  assert(aVerify.checkpoint_ok === true, `Checkpoint missing after reload: ${aVerifyRaw}`);
  assert(aVerify.snapshot_ok === true, `Snapshot missing/corrupted after reload: ${aVerifyRaw}`);
  assert(aVerify.balance_ok === true, `Balance projection missing after reload: ${aVerifyRaw}`);
  assert(aVerify.summary_ok === true, `Summary projection missing after reload: ${aVerifyRaw}`);

  // 6. Real Chromium cross-tab versionchange: Tab A opens v2 while Tab B holds v1 -> Tab B closes with VersionChange
  const vcRaw = await pageA.evaluate((db) => globalThis.__eventingHarness.runVersionChangeUpgrade(db), dbName);
  const vc = JSON.parse(vcRaw);
  assert(vc.ok === true && vc.upgraded === true, `Tab A v2 upgrade failed: ${vcRaw}`);
  const bStatusRaw = await pageB.evaluate(() => globalThis.__eventingHarness.readPhaseBCloseStatus());
  const bStatus = JSON.parse(bStatusRaw);
  assert(bStatus.ok === true, `Tab B close status failed: ${bStatusRaw}`);
  assert(bStatus.is_closed === true, `Tab B should close on versionchange: ${bStatusRaw}`);
  assert(bStatus.reason === "VersionChange", `Tab B close reason should be VersionChange: ${bStatusRaw}`);
  assert(bStatus.broadcast_available === false, `Tab B BroadcastChannel should close on versionchange: ${bStatusRaw}`);

  const bCloseRaw = await pageB.evaluate(() => globalThis.__eventingHarness.closePhaseBSubscriber());
  assert(JSON.parse(bCloseRaw).ok === true, `Tab B cleanup failed: ${bCloseRaw}`);

  assert(consoleErrors.length === 0, `Unexpected browser console/page errors:\n${consoleErrors.join("\n")}`);

  console.log("✅ Chromium IndexedDB E2E passed: reload durability, inline projections + rollback, two-tab BroadcastChannel sync, concurrent Promise.all ConcurrencyConflict race, and cross-tab versionchange");
} finally {
  if (browser) await browser.close();
  server.close();
}
