import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import * as fs from "node:fs/promises";
import * as os from "node:os";
import * as path from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import {
  Clock,
  EventId,
  EventType,
  ExpectedVersion,
  GlobalPosition,
  Payload,
  ProjectionName,
  ProposedEvent,
  Result,
  StreamId,
  Timestamp,
} from "@moonrockz/eventing";
import {
  BusyTimeout,
  FileJournalMode,
  SqliteConfig,
  SqliteDatabase,
  SqliteFilePath,
  type SqliteInlineProjection,
  type SqliteTransaction,
  SqliteValue,
} from "@moonrockz/eventing-sqlite";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isOk(res)) {
    return res.ok;
  }
  throw new Error(`Expected ok result, got err: ${JSON.stringify(res.err)}`);
}

test("SQLite config smart constructors validate paths and busy timeouts and reject file storage on JS", async () => {
  assert.ok(Result.isErr(SqliteFilePath.parse("")));
  assert.ok(Result.isErr(SqliteFilePath.parse("  ")));
  const memErr = SqliteFilePath.parse(":memory:");
  assert.ok(Result.isErr(memErr));
  assert.ok("reservedMemoryPath" in memErr.err);
  const okPath = unwrap(SqliteFilePath.parse("/tmp/events.db"));
  assert.equal(okPath, "/tmp/events.db");

  assert.ok(Result.isErr(BusyTimeout.parse(-1)));
  const floatBt = BusyTimeout.parse(1.5);
  assert.ok(Result.isErr(floatBt));
  assert.ok("invalidInteger" in floatBt.err);
  const nanBt = BusyTimeout.parse(Number.NaN);
  assert.ok(Result.isErr(nanBt));
  assert.ok("invalidInteger" in nanBt.err);
  assert.equal(unwrap(BusyTimeout.parse(5000)), 5000);

  const fileOpen = await SqliteDatabase.open(
    SqliteConfig.file(okPath, { journalMode: FileJournalMode.wal() }),
  );
  assert.ok(Result.isErr(fileOpen));
  assert.ok("unsupportedTargetStorage" in fileOpen.err);
  assert.equal(fileOpen.err.unsupportedTargetStorage.target, "js");
});

test("SQLite opens without MOONSQLITE_ENGINE by auto-resolving @sqlite.org/sqlite-wasm", async () => {
  const prevEngine = process.env["MOONSQLITE_ENGINE"];
  delete process.env["MOONSQLITE_ENGINE"];
  try {
    const db = unwrap(await SqliteDatabase.open(SqliteConfig.inMemory()));
    try {
      assert.equal(db.isClosed(), false);
      const row = unwrap(await db.queryOne("SELECT 1 + 1 AS total"));
      assert.ok(row !== undefined);
      assert.deepEqual(row.byName("total"), { int64: 2n });
    } finally {
      await db.close();
      assert.equal(db.isClosed(), true);
    }
  } finally {
    if (prevEngine !== undefined) {
      process.env["MOONSQLITE_ENGINE"] = prevEngine;
    } else {
      delete process.env["MOONSQLITE_ENGINE"];
    }
  }
});

test("SQLite returns typed driverError in a fresh child process when @sqlite.org/sqlite-wasm peer is missing", async () => {
  const tmpDir = await fs.mkdtemp(
    path.join(os.tmpdir(), "eventing-ts-sqlite-missing-peer-"),
  );
  try {
    // Copy only @moonrockz/eventing and @moonrockz/eventing-sqlite into isolated node_modules (NO @sqlite.org/sqlite-wasm)
    const nm = path.join(tmpDir, "node_modules", "@moonrockz");
    await fs.mkdir(path.join(nm, "eventing"), { recursive: true });
    await fs.mkdir(path.join(nm, "eventing-sqlite"), { recursive: true });
    const repoRoot = path.resolve(import.meta.dirname, "..", "..");
    for (const pkg of ["eventing", "eventing-sqlite"] as const) {
      await fs.copyFile(
        path.join(repoRoot, "packages", pkg, "package.json"),
        path.join(nm, pkg, "package.json"),
      );
      await fs.cp(
        path.join(repoRoot, "packages", pkg, "dist"),
        path.join(nm, pkg, "dist"),
        { recursive: true },
      );
    }
    await fs.writeFile(
      path.join(tmpDir, "package.json"),
      JSON.stringify({ name: "isolated-check", type: "module" }),
    );
    const checkScript = path.join(tmpDir, "check.mjs");
    await fs.writeFile(
      checkScript,
      `
import { Result } from "@moonrockz/eventing";
import { SqliteConfig, SqliteDatabase } from "@moonrockz/eventing-sqlite";
const res = await SqliteDatabase.open(SqliteConfig.inMemory());
if (!Result.isErr(res) || !("driverError" in res.err)) {
  console.error("Unexpected result:", JSON.stringify(res));
  process.exit(1);
}
console.log(JSON.stringify(res));
`,
    );

    const env = { ...process.env };
    delete env["MOONSQLITE_ENGINE"];
    const stdout = execFileSync(process.execPath, [checkScript], {
      cwd: tmpDir,
      env,
      encoding: "utf8",
    });
    const parsed = JSON.parse(stdout.trim()) as {
      err?: { driverError?: { reason?: string } };
    };
    assert.ok(parsed.err?.driverError?.reason);
    assert.match(parsed.err.driverError.reason, /@sqlite\.org\/sqlite-wasm/);
    // Ensure file URL helper import stays used for strict TS
    assert.ok(pathToFileURL(checkScript).href.startsWith("file://"));
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test("SQLite supports all 12 SqliteValue variants, non-finite doubles, binary immutability, and SqliteRow accessors", async () => {
  const db = unwrap(await SqliteDatabase.open(SqliteConfig.inMemory()));
  try {
    unwrap(
      await db.execute(
        "CREATE TABLE vals (id INTEGER PRIMARY KEY, i64 INTEGER, d REAL, t TEXT, b BLOB, n INTEGER)",
      ),
    );
    const rawBytes = new Uint8Array([10, 20, 30]);
    const big = 9_007_199_254_740_993n;
    unwrap(
      await db.execute(
        "INSERT INTO vals (id, i64, d, t, b, n) VALUES (?, ?, ?, ?, ?, ?)",
        [
          unwrap(SqliteValue.int(1)),
          unwrap(SqliteValue.int64(big)),
          SqliteValue.double(3.5),
          SqliteValue.text("hello"),
          SqliteValue.blob(rawBytes),
          SqliteValue.null(),
        ],
      ),
    );
    // Mutating caller buffer after passing to SqliteValue.blob must not affect stored bytes
    rawBytes[0] = 255;

    const row = unwrap(
      await db.queryOne("SELECT id, i64, d, t, b, n FROM vals WHERE id = 1"),
    );
    assert.ok(row !== undefined);
    assert.deepEqual(row.columns, ["id", "i64", "d", "t", "b", "n"]);
    assert.deepEqual(row.byName("i64"), { int64: big });
    assert.deepEqual(row.byName("d"), { double: 3.5 });
    assert.deepEqual(row.byName("t"), { text: "hello" });
    assert.deepEqual(row.byName("n"), { null: {} });
    assert.equal(row.byName("missing"), undefined);
    assert.ok(Result.isErr(row.get(-1)));
    assert.ok(Result.isErr(row.get(99)));

    const blobCol = unwrap(row.get(4));
    assert.ok("blob" in blobCol);
    if ("blob" in blobCol) {
      const read1 = blobCol.blob.toBytes();
      assert.deepEqual(Array.from(read1), [10, 20, 30]);
      read1[0] = 99;
      assert.deepEqual(Array.from(blobCol.blob.toBytes()), [10, 20, 30]);
    }

    // Non-finite IEEE-754 double round-trip (Infinity / -Infinity)
    const infRow = unwrap(
      await db.queryOne("SELECT ? AS pos_inf, ? AS neg_inf", [
        SqliteValue.double(Infinity),
        SqliteValue.double(-Infinity),
      ]),
    );
    assert.ok(infRow !== undefined);
    assert.deepEqual(infRow.byName("pos_inf"), { double: Infinity });
    assert.deepEqual(infRow.byName("neg_inf"), { double: -Infinity });

    // Construct and inspect remaining SqliteValue variants cleanly
    assert.deepEqual(SqliteValue.bool(true), { bool: true });
    assert.deepEqual(SqliteValue.time("2026-12-09T00:00:00Z"), {
      time: "2026-12-09T00:00:00Z",
    });
    assert.deepEqual(SqliteValue.numeric("123.45"), { numeric: "123.45" });
    assert.deepEqual(SqliteValue.json('{"k":1}'), { json: '{"k":1}' });
    const uuidVal = SqliteValue.uuid(new Uint8Array(16).fill(7));
    assert.ok("uuid" in uuidVal);
    const arrVal = SqliteValue.array([SqliteValue.text("a"), SqliteValue.null()]);
    assert.ok("array" in arrVal);
    assert.ok(Result.isErr(SqliteValue.int(2 ** 40)));
    assert.ok(Result.isErr(SqliteValue.int64(2n ** 64n)));
  } finally {
    await db.close();
  }
});

test("SQLite inline projections run atomically, rollback on err/throw/thenable/re-entry, and invalidate stale tx", async () => {
  const db = unwrap(
    await SqliteDatabase.open(
      SqliteConfig.inMemory({
        clock: Clock.fixed(unwrap(Timestamp.parse(50_000n))),
      }),
    ),
  );
  try {
    unwrap(
      await db.execute(
        "CREATE TABLE balances (stream_id TEXT PRIMARY KEY, amount INTEGER NOT NULL) STRICT",
      ),
    );
    unwrap(
      await db.execute(
        "CREATE TABLE audit (seq INTEGER PRIMARY KEY AUTOINCREMENT, stream_id TEXT NOT NULL, observed INTEGER NOT NULL) STRICT",
      ),
    );

    const baseStore = db.eventStore();
    let stashedTx: SqliteTransaction | undefined;

    // Hook A updates balances; Hook B observes Hook A's uncommitted write and logs to audit
    const projectedStore = baseStore
      .withInlineProjection((tx, events) => {
        stashedTx = tx;
        for (const ev of events) {
          const jsonObj =
            "json" in ev.data &&
            typeof ev.data.json === "object" &&
            ev.data.json !== null &&
            !Array.isArray(ev.data.json)
              ? (ev.data.json as Readonly<Record<string, unknown>>)
              : undefined;
          const delta = BigInt(Number(jsonObj?.["amount"] ?? 0));
          const res = tx.execute(
            "INSERT INTO balances (stream_id, amount) VALUES (?, ?) ON CONFLICT(stream_id) DO UPDATE SET amount = balances.amount + excluded.amount",
            [SqliteValue.text(ev.streamId), unwrap(SqliteValue.int64(delta))],
          );
          if (Result.isErr(res)) return res;
        }
        return Result.ok(undefined);
      })
      .withInlineProjection((tx, events) => {
        for (const ev of events) {
          const rowRes = tx.queryOne(
            "SELECT amount FROM balances WHERE stream_id = ?",
            [SqliteValue.text(ev.streamId)],
          );
          if (Result.isErr(rowRes)) return rowRes;
          const amountVal = rowRes.ok?.byName("amount");
          if (amountVal === undefined || !("int64" in amountVal)) {
            return Result.err({
              storageError: { reason: "expected Hook A balance row" },
            });
          }
          const ins = tx.execute(
            "INSERT INTO audit (stream_id, observed) VALUES (?, ?)",
            [SqliteValue.text(ev.streamId), amountVal],
          );
          if (Result.isErr(ins)) return ins;
        }
        return Result.ok(undefined);
      });

    // Base store append does NOT trigger hooks
    unwrap(
      await baseStore.append(
        unwrap(StreamId.parse("plain-1")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("p-1")),
            eventType: unwrap(EventType.parse("acct.opened.v1")),
            payload: unwrap(Payload.json({ amount: 999 })),
          }),
        ],
      ),
    );
    assert.equal(
      unwrap(
        await db.queryOne("SELECT amount FROM balances WHERE stream_id = 'plain-1'"),
      ),
      undefined,
    );

    // Projected store runs Hook A -> Hook B atomically
    unwrap(
      await projectedStore.append(
        unwrap(StreamId.parse("acct-1")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("e-1")),
            eventType: unwrap(EventType.parse("acct.deposited.v1")),
            payload: unwrap(Payload.json({ amount: 250 })),
          }),
        ],
      ),
    );
    const balRow = unwrap(
      await db.queryOne("SELECT amount FROM balances WHERE stream_id = 'acct-1'"),
    );
    assert.deepEqual(balRow?.byName("amount"), { int64: 250n });
    const auditRow = unwrap(
      await db.queryOne("SELECT observed FROM audit WHERE stream_id = 'acct-1'"),
    );
    assert.deepEqual(auditRow?.byName("observed"), { int64: 250n });

    // Stale tx handle used after projection returns fails cleanly
    assert.ok(stashedTx !== undefined);
    const staleRes = stashedTx.execute("SELECT 1");
    assert.ok(Result.isErr(staleRes));
    assert.ok("storageError" in staleRes.err);
    assert.match(staleRes.err.storageError.reason, /no longer active/);

    // 1. Failing Result.err rolls back events + earlier projection writes
    const errStore = projectedStore.withInlineProjection(() =>
      Result.err({ storageError: { reason: "deliberate projection failure" } }),
    );
    const errRes = await errStore.append(
      unwrap(StreamId.parse("acct-err")),
      ExpectedVersion.noStream(),
      [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-err")),
          eventType: unwrap(EventType.parse("acct.deposited.v1")),
          payload: unwrap(Payload.json({ amount: 100 })),
        }),
      ],
    );
    assert.ok(Result.isErr(errRes));
    assert.ok("storageError" in errRes.err);
    assert.match(errRes.err.storageError.reason, /deliberate projection failure/);
    assert.equal(
      unwrap(
        await baseStore.streamVersion(unwrap(StreamId.parse("acct-err"))),
      ),
      undefined,
    );
    assert.equal(
      unwrap(
        await db.queryOne("SELECT amount FROM balances WHERE stream_id = 'acct-err'"),
      ),
      undefined,
    );

    // 2. Throwing projection rolls back cleanly without hanging subsequent calls
    const throwStore = baseStore.withInlineProjection(() => {
      throw new Error("boom inside sqlite projection");
    });
    const throwRes = await throwStore.append(
      unwrap(StreamId.parse("acct-throw")),
      ExpectedVersion.noStream(),
      [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-throw")),
          eventType: unwrap(EventType.parse("acct.deposited.v1")),
          payload: unwrap(Payload.json({ amount: 10 })),
        }),
      ],
    );
    assert.ok(Result.isErr(throwRes));
    assert.ok("storageError" in throwRes.err);
    assert.match(throwRes.err.storageError.reason, /boom inside sqlite projection/);

    // 3. Projection returning a Promise/thenable rolls back cleanly
    const asyncStore = baseStore.withInlineProjection(
      (() => Promise.resolve(Result.ok(undefined))) as unknown as SqliteInlineProjection,
    );
    const asyncRes = await asyncStore.append(
      unwrap(StreamId.parse("acct-async")),
      ExpectedVersion.noStream(),
      [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-async")),
          eventType: unwrap(EventType.parse("acct.deposited.v1")),
          payload: unwrap(Payload.json({ amount: 10 })),
        }),
      ],
    );
    assert.ok(Result.isErr(asyncRes));
    assert.ok("storageError" in asyncRes.err);
    assert.match(asyncRes.err.storageError.reason, /thenable|Promise/i);

    // 4. Re-entrant db.execute inside inline projection fails immediately without deadlocking
    let reentrantPromise: Promise<Result<bigint, unknown>> | undefined;
    const reentrantStore = baseStore.withInlineProjection(() => {
      reentrantPromise = db.execute("SELECT 1");
      return Result.err({ storageError: { reason: "aborted after re-entry check" } });
    });
    const reentrantAppend = await reentrantStore.append(
      unwrap(StreamId.parse("acct-reenter")),
      ExpectedVersion.noStream(),
      [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-reenter")),
          eventType: unwrap(EventType.parse("acct.deposited.v1")),
          payload: unwrap(Payload.json({ amount: 10 })),
        }),
      ],
    );
    assert.ok(Result.isErr(reentrantAppend));
    assert.ok(reentrantPromise !== undefined);
    const reentrantRes = await reentrantPromise;
    assert.ok(Result.isErr(reentrantRes));

    // Verify database is still healthy and responsive after all rollback cases
    const postHealth = unwrap(
      await baseStore.append(
        unwrap(StreamId.parse("acct-healthy")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("e-healthy")),
            eventType: unwrap(EventType.parse("acct.opened.v1")),
            payload: unwrap(Payload.json({ ok: true })),
          }),
        ],
      ),
    );
    assert.equal(postHealth.nextExpectedVersion, 1n);
  } finally {
    await db.close();
  }
});

test("SQLite Clock.custom serializes concurrent appends and checkpoint saves", async () => {
  let ticks = 5000n;
  const clock = Clock.custom(() => {
    ticks += 50n;
    return unwrap(Timestamp.parse(ticks));
  });
  const db = unwrap(
    await SqliteDatabase.open(SqliteConfig.inMemory({ clock })),
  );
  try {
    const es = db.eventStore();
    const cs = db.checkpointStore();
    const [r1, r2, r3] = await Promise.all([
      es.append(
        unwrap(StreamId.parse("sc-1")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("sc-e-1")),
            eventType: unwrap(EventType.parse("tick.v1")),
            payload: unwrap(Payload.json({ n: 1 })),
          }),
        ],
      ),
      es.append(
        unwrap(StreamId.parse("sc-2")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("sc-e-2")),
            eventType: unwrap(EventType.parse("tick.v1")),
            payload: unwrap(Payload.json({ n: 2 })),
          }),
        ],
      ),
      cs.save(
        unwrap(ProjectionName.parse("p-1")),
        unwrap(GlobalPosition.parse(1n)),
      ),
    ]);
    assert.equal(unwrap(r1).recordedEvents[0]?.recordedAt, 5050n);
    assert.equal(unwrap(r2).recordedEvents[0]?.recordedAt, 5100n);
    unwrap(r3);
  } finally {
    await db.close();
  }
});
