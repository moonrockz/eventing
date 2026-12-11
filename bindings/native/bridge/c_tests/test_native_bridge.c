/*
 * Standalone C-host integration tests for bindings/native/bridge.
 *
 * Linked and executed against BOTH:
 *   1. Symbol-localized static archive (libeventing_native.a)
 *   2. Symbol-filtered shared library (libeventing_native.so / .dylib)
 */
#define _POSIX_C_SOURCE 200809L

#include "../eventing_native.h"

#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int str_contains(const uint8_t *buf, int32_t len, const char *needle) {
  if (!buf || len <= 0 || !needle) return 0;
  size_t nlen = strlen(needle);
  if (nlen == 0 || (size_t)len < nlen) return 0;
  for (size_t i = 0; i + nlen <= (size_t)len; i++) {
    if (memcmp(buf + i, needle, nlen) == 0) return 1;
  }
  return 0;
}

static uint64_t parse_handle_id(const uint8_t *buf, int32_t len) {
  const char *key = "\"handleId\":\"";
  size_t klen = strlen(key);
  for (int32_t i = 0; i + (int32_t)klen < len; i++) {
    if (memcmp(buf + i, key, klen) == 0) {
      int32_t start = i + (int32_t)klen;
      uint64_t val = 0;
      for (int32_t j = start; j < len && buf[j] != '"'; j++) {
        assert(buf[j] >= '0' && buf[j] <= '9');
        val = val * 10ULL + (uint64_t)(buf[j] - '0');
      }
      return val;
    }
  }
  fprintf(stderr, "Failed to find handleId in: %.*s\n", len, (const char *)buf);
  abort();
}

static void submit_and_wait(
    uint64_t sid,
    uint64_t req_id,
    uint32_t op,
    uint64_t handle_id,
    const char *json,
    int32_t blob_count,
    const uint8_t *const *blob_ptrs,
    const int32_t *blob_lens,
    eventing_event_t *out) {
  int32_t jlen = json ? (int32_t)strlen(json) : 0;
  int32_t rc = eventing_native_submit(
      sid, req_id, op, handle_id,
      (const uint8_t *)json, jlen,
      blob_count, blob_ptrs, blob_lens);
  assert(rc == EVENTING_OK);
  rc = eventing_native_next_event(sid, out);
  assert(rc == EVENTING_OK);
  assert(out->session_id == sid);
  assert(out->req_id == req_id);
  assert(out->kind == EVENTING_EVENT_RESPONSE);
}

static void test_wire_version(void) {
  assert(eventing_native_wire_version() == EVENTING_WIRE_VERSION);
  assert(eventing_native_wire_version() == 1);
  printf("  [PASS] test_wire_version\n");
}

static void test_core_validate_primitive(uint64_t sid) {
  const char *ok_cases[] = {
    "{\"kind\":\"streamId\",\"value\":\"order-1\"}",
    "{\"kind\":\"streamType\",\"value\":\"order\"}",
    "{\"kind\":\"eventId\",\"value\":\"evt-1\"}",
    "{\"kind\":\"eventType\",\"value\":\"OrderCreated\"}",
    "{\"kind\":\"contentType\",\"value\":\"application/octet-stream\"}",
    "{\"kind\":\"correlationId\",\"value\":\"corr-1\"}",
    "{\"kind\":\"causationId\",\"value\":\"cause-1\"}",
    "{\"kind\":\"projectionName\",\"value\":\"proj-1\"}",
    "{\"kind\":\"streamVersion\",\"value\":\"9223372036854775807\"}",
    "{\"kind\":\"globalPosition\",\"value\":\"1\"}",
    "{\"kind\":\"snapshotVersion\",\"value\":\"42\"}",
    "{\"kind\":\"schemaVersion\",\"value\":2}",
    "{\"kind\":\"batchSize\",\"value\":100}",
    "{\"kind\":\"retryPolicy\",\"value\":3}",
    "{\"kind\":\"timestamp\",\"value\":\"0\"}"
  };
  for (size_t i = 0; i < sizeof(ok_cases) / sizeof(ok_cases[0]); i++) {
    eventing_event_t ev;
    submit_and_wait(sid, 100 + i, OP_CORE_VALIDATE_PRIMITIVE, 0, ok_cases[i], 0, NULL, NULL, &ev);
    if (!str_contains(ev.json_ptr, ev.json_len, "\"ok\":")) {
      fprintf(stderr, "Expected ok for %s, got: %.*s\n", ok_cases[i], ev.json_len, (char *)ev.json_ptr);
      abort();
    }
    eventing_native_event_free(&ev);
  }

  /* Verify Unicode White_Space (U+00A0 NBSP = 0xC2 0xA0) is rejected as surroundingWhitespace */
  const char nbsp_case[] = "{\"kind\":\"streamId\",\"value\":\"\xC2\xA0order-1\"}";
  eventing_event_t ev;
  submit_and_wait(sid, 200, OP_CORE_VALIDATE_PRIMITIVE, 0, nbsp_case, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"surroundingWhitespace\""));
  eventing_native_event_free(&ev);

  /* Verify negative timestamp is rejected */
  submit_and_wait(sid, 201, OP_CORE_VALIDATE_PRIMITIVE, 0,
                  "{\"kind\":\"timestamp\",\"value\":\"-1\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"negative\""));
  eventing_native_event_free(&ev);

  /* Verify non-positive streamVersion is rejected */
  submit_and_wait(sid, 202, OP_CORE_VALIDATE_PRIMITIVE, 0,
                  "{\"kind\":\"streamVersion\",\"value\":\"0\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"nonPositive\""));
  eventing_native_event_free(&ev);

  printf("  [PASS] test_core_validate_primitive (all 15 primitives + Unicode White_Space)\n");
}

static void test_sqlite_jsonl_binary_and_custom_clock(uint64_t sid) {
  eventing_event_t ev;

  /* 1. Open in-memory SQLite database with custom clock */
  submit_and_wait(sid, 300, OP_SQLITE_OPEN, 0,
                  "{\"storage\":{\"memory\":{}},\"clockMode\":\"custom\",\"initialMillis\":\"1000\"}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"handleId\""));
  uint64_t db_hid = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  /* 2. Open JSONL store in temp dir with custom clock */
  char tmp_tmpl[] = "/tmp/eventing-native-jsonl-XXXXXX";
  char *tmp_dir = mkdtemp(tmp_tmpl);
  assert(tmp_dir != NULL);
  char open_jsonl[512];
  snprintf(open_jsonl, sizeof(open_jsonl),
           "{\"rootDir\":\"%s\",\"layout\":{\"singleLog\":{}},\"clockMode\":\"custom\",\"initialMillis\":\"2000\"}",
           tmp_dir);
  submit_and_wait(sid, 301, OP_JSONL_OPEN, 0, open_jsonl, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"handleId\""));
  uint64_t jsonl_hid = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  /* 3. Submit binary payload on both stores and immediately clobber+free caller buffer */
  const uint8_t expected_blob[6] = { 0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x42 };
  const char *append_sql =
      "{\"streamId\":\"bin-1\",\"expectedVersion\":{\"noStream\":{}},\"timestamp\":\"1733700000123\","
      "\"events\":[{\"eventId\":\"e-1\",\"eventType\":\"BlobSaved\",\"schemaVersion\":1,"
      "\"payload\":{\"binary\":{\"blobIndex\":0,\"contentType\":\"application/octet-stream\"}}}]}";
  const char *append_jsonl =
      "{\"streamId\":\"bin-1\",\"expectedVersion\":{\"noStream\":{}},\"timestamp\":\"1733700000456\","
      "\"events\":[{\"eventId\":\"e-1\",\"eventType\":\"BlobSaved\",\"schemaVersion\":1,"
      "\"payload\":{\"binary\":{\"blobIndex\":0,\"contentType\":\"application/octet-stream\"}}}]}";

  uint8_t *heap_blob1 = (uint8_t *)malloc(6);
  uint8_t *heap_blob2 = (uint8_t *)malloc(6);
  memcpy(heap_blob1, expected_blob, 6);
  memcpy(heap_blob2, expected_blob, 6);
  const uint8_t *ptrs1[1] = { heap_blob1 };
  const uint8_t *ptrs2[1] = { heap_blob2 };
  const int32_t lens[1] = { 6 };

  int32_t rc1 = eventing_native_submit(
      sid, 302, OP_SQLITE_APPEND, db_hid,
      (const uint8_t *)append_sql, (int32_t)strlen(append_sql), 1, ptrs1, lens);
  int32_t rc2 = eventing_native_submit(
      sid, 303, OP_JSONL_APPEND, jsonl_hid,
      (const uint8_t *)append_jsonl, (int32_t)strlen(append_jsonl), 1, ptrs2, lens);
  assert(rc1 == EVENTING_OK && rc2 == EVENTING_OK);

  /* Poison and free caller memory immediately after submit returns! */
  memset(heap_blob1, 0xFF, 6);
  memset(heap_blob2, 0xFF, 6);
  free(heap_blob1);
  free(heap_blob2);

  /* Receive both responses (in either completion order) */
  int seen_sql = 0, seen_jsonl = 0;
  for (int i = 0; i < 2; i++) {
    assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
    assert(ev.kind == EVENTING_EVENT_RESPONSE);
    assert(ev.blob_count == 1);
    assert(ev.blob_lens[0] == 6);
    assert(memcmp(ev.blob_ptrs[0], expected_blob, 6) == 0);
    if (ev.req_id == 302) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"recordedAt\":\"1733700000123\""));
      seen_sql = 1;
    } else if (ev.req_id == 303) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"recordedAt\":\"1733700000456\""));
      seen_jsonl = 1;
    } else {
      abort();
    }
    eventing_native_event_free(&ev);
  }
  assert(seen_sql && seen_jsonl);

  /* 4. Read back from SQLite and JSONL and verify intact binary bytes */
  submit_and_wait(sid, 304, OP_SQLITE_READ_STREAM, db_hid, "{\"streamId\":\"bin-1\"}", 0, NULL, NULL, &ev);
  assert(ev.blob_count == 1 && ev.blob_lens[0] == 6 && memcmp(ev.blob_ptrs[0], expected_blob, 6) == 0);
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 305, OP_JSONL_READ_STREAM, jsonl_hid, "{\"streamId\":\"bin-1\"}", 0, NULL, NULL, &ev);
  assert(ev.blob_count == 1 && ev.blob_lens[0] == 6 && memcmp(ev.blob_ptrs[0], expected_blob, 6) == 0);
  eventing_native_event_free(&ev);

  /* 5. Test checkpoints & snapshots on SQLite */
  submit_and_wait(sid, 306, OP_SQLITE_CHECKPOINT_SAVE, db_hid,
                  "{\"projectionName\":\"p1\",\"globalPosition\":\"1\",\"timestamp\":\"1733700000999\"}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 307, OP_SQLITE_CHECKPOINT_LOAD, db_hid,
                  "{\"projectionName\":\"p1\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"ok\":\"1\""));
  eventing_native_event_free(&ev);

  /* Close both stores */
  submit_and_wait(sid, 308, OP_SQLITE_CLOSE, db_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 309, OP_JSONL_CLOSE, jsonl_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  printf("  [PASS] test_sqlite_jsonl_binary_and_custom_clock\n");
}

static void test_bridge_errors_and_isolation(void) {
  uint64_t sid_a = eventing_native_open_session();
  uint64_t sid_b = eventing_native_open_session();
  assert(sid_a != 0 && sid_b != 0 && sid_a != sid_b);

  eventing_event_t ev;
  /* Open SQLite handle in session A */
  submit_and_wait(sid_a, 1, OP_SQLITE_OPEN, 0,
                  "{\"storage\":{\"memory\":{}},\"clockMode\":\"system\",\"initialMillis\":\"0\"}",
                  0, NULL, NULL, &ev);
  uint64_t sql_hid = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  /* Unknown handle -> invalidHandle */
  submit_and_wait(sid_a, 2, OP_SQLITE_IS_CLOSED, 999999ULL, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"invalidHandle\""));
  eventing_native_event_free(&ev);

  /* Wrong handle kind (JSONL op on SQLite handle) -> wrongHandleKind */
  submit_and_wait(sid_a, 3, OP_JSONL_IS_CLOSED, sql_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"wrongHandleKind\""));
  eventing_native_event_free(&ev);

  /* Cross-session handle (session B using session A's handle) -> invalidHandle */
  submit_and_wait(sid_b, 4, OP_SQLITE_IS_CLOSED, sql_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"invalidHandle\""));
  eventing_native_event_free(&ev);

  /* Invalid UTF-8 bytes -> invalidUtf8 */
  const uint8_t bad_utf8[2] = { 0xFF, 0xFE };
  assert(eventing_native_submit(sid_a, 5, OP_CORE_VALIDATE_PRIMITIVE, 0, bad_utf8, 2, 0, NULL, NULL) == EVENTING_OK);
  assert(eventing_native_next_event(sid_a, &ev) == EVENTING_OK);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"invalidUtf8\""));
  eventing_native_event_free(&ev);

  /* Close handle, check isClosed == true, then use -> handleClosed */
  submit_and_wait(sid_a, 6, OP_SQLITE_CLOSE, sql_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  submit_and_wait(sid_a, 7, OP_SQLITE_IS_CLOSED, sql_hid, "{}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":true}"));
  eventing_native_event_free(&ev);

  submit_and_wait(sid_a, 8, OP_SQLITE_STREAM_VERSION, sql_hid, "{\"streamId\":\"s1\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"handleClosed\""));
  eventing_native_event_free(&ev);

  assert(eventing_native_close_session(sid_a) == EVENTING_OK);
  assert(eventing_native_close_session(sid_b) == EVENTING_OK);
  /* Closing twice is idempotent */
  assert(eventing_native_close_session(sid_a) == EVENTING_OK);
  /* Submitting to closed session returns EVENTING_ERR_SESSION_CLOSED */
  assert(eventing_native_submit(sid_a, 9, OP_CORE_VALIDATE_PRIMITIVE, 0, (const uint8_t *)"{}", 2, 0, NULL, NULL) ==
         EVENTING_ERR_SESSION_CLOSED);

  printf("  [PASS] test_bridge_errors_and_isolation\n");
}

static void *worker_thread_fn(void *arg) {
  int tid = *(int *)arg;
  uint64_t sid = eventing_native_open_session();
  assert(sid != 0);

  eventing_event_t ev;
  submit_and_wait(sid, 1, OP_SQLITE_OPEN, 0,
                  "{\"storage\":{\"memory\":{}},\"clockMode\":\"fixed\",\"initialMillis\":\"5000\"}",
                  0, NULL, NULL, &ev);
  uint64_t hid = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  for (int i = 1; i <= 15; i++) {
    char append_req[512];
    snprintf(append_req, sizeof(append_req),
             "{\"streamId\":\"t-%d\",\"expectedVersion\":{\"any\":{}},"
             "\"events\":[{\"eventId\":\"e-%d-%d\",\"eventType\":\"Tick\",\"schemaVersion\":1,"
             "\"payload\":{\"json\":{\"n\":%d}}}]}",
             tid, tid, i, i);
    submit_and_wait(sid, (uint64_t)(10 + i), OP_SQLITE_APPEND, hid, append_req, 0, NULL, NULL, &ev);
    assert(str_contains(ev.json_ptr, ev.json_len, "\"ok\":"));
    eventing_native_event_free(&ev);
  }

  char ver_req[128];
  snprintf(ver_req, sizeof(ver_req), "{\"streamId\":\"t-%d\"}", tid);
  submit_and_wait(sid, 99, OP_SQLITE_STREAM_VERSION, hid, ver_req, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"ok\":\"15\""));
  eventing_native_event_free(&ev);

  assert(eventing_native_close_session(sid) == EVENTING_OK);
  return NULL;
}

static void test_multithreaded_concurrent_sessions(void) {
  pthread_t threads[4];
  int ids[4] = { 1, 2, 3, 4 };
  for (int i = 0; i < 4; i++) {
    assert(pthread_create(&threads[i], NULL, worker_thread_fn, &ids[i]) == 0);
  }
  for (int i = 0; i < 4; i++) {
    assert(pthread_join(threads[i], NULL) == 0);
  }
  printf("  [PASS] test_multithreaded_concurrent_sessions (4 threads x 15 SQLite appends)\n");
}

typedef struct {
  uint64_t sid;
  int got_shutdown;
} shutdown_ctx_t;

static void *waiter_thread_fn(void *arg) {
  shutdown_ctx_t *ctx = (shutdown_ctx_t *)arg;
  eventing_event_t ev;
  int32_t rc = eventing_native_next_event(ctx->sid, &ev);
  if (rc == EVENTING_OK && ev.kind == EVENTING_EVENT_SHUTDOWN) {
    ctx->got_shutdown = 1;
    eventing_native_event_free(&ev);
  }
  return NULL;
}

static void test_session_shutdown_wakeup(void) {
  uint64_t sid = eventing_native_open_session();
  assert(sid != 0);
  shutdown_ctx_t ctx = { sid, 0 };
  pthread_t waiter;
  assert(pthread_create(&waiter, NULL, waiter_thread_fn, &ctx) == 0);
  struct timespec nap = { 0, 30 * 1000 * 1000 }; /* 30 ms */
  nanosleep(&nap, NULL);
  assert(eventing_native_close_session(sid) == EVENTING_OK);
  assert(pthread_join(waiter, NULL) == 0);
  assert(ctx.got_shutdown == 1);
  printf("  [PASS] test_session_shutdown_wakeup\n");
}

static volatile sig_atomic_t g_sigterm_caught = 0;

static void on_sigterm(int sig) {
  (void)sig;
  g_sigterm_caught = 1;
}

static void test_sigterm_not_hijacked(uint64_t sid) {
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = on_sigterm;
  sigemptyset(&sa.sa_mask);
  assert(sigaction(SIGTERM, &sa, NULL) == 0);

  /* Ensure runtime is active and has completed event loop setup */
  eventing_event_t ev;
  submit_and_wait(sid, 800, OP_CORE_VALIDATE_PRIMITIVE, 0,
                  "{\"kind\":\"streamId\",\"value\":\"before-sigterm\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"before-sigterm\""));
  eventing_native_event_free(&ev);

  /* Raise SIGTERM against our own process */
  assert(kill(getpid(), SIGTERM) == 0);
  struct timespec nap = { 0, 20 * 1000 * 1000 };
  nanosleep(&nap, NULL);
  assert(g_sigterm_caught == 1);

  /* Verify bridge remains completely responsive after SIGTERM */
  submit_and_wait(sid, 801, OP_CORE_VALIDATE_PRIMITIVE, 0,
                  "{\"kind\":\"streamId\",\"value\":\"after-sigterm\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"after-sigterm\""));
  eventing_native_event_free(&ev);

  printf("  [PASS] test_sigterm_not_hijacked\n");
}

static void test_sqlite_inline_projections_nonblocking_and_rollback(uint64_t sid) {
  eventing_event_t ev;

  /* Open two independent SQLite databases */
  submit_and_wait(sid, 400, OP_SQLITE_OPEN, 0,
                  "{\"storage\":{\"memory\":{}},\"clockMode\":\"fixed\",\"initialMillis\":\"1000\"}",
                  0, NULL, NULL, &ev);
  uint64_t db1 = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 401, OP_SQLITE_OPEN, 0,
                  "{\"storage\":{\"memory\":{}},\"clockMode\":\"fixed\",\"initialMillis\":\"1000\"}",
                  0, NULL, NULL, &ev);
  uint64_t db2 = parse_handle_id(ev.json_ptr, ev.json_len);
  eventing_native_event_free(&ev);

  /* Create projection table in db1 */
  submit_and_wait(sid, 402, OP_SQLITE_EXECUTE, db1,
                  "{\"sql\":\"CREATE TABLE balances (id TEXT PRIMARY KEY, amount INTEGER)\",\"params\":[]}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"ok\":"));
  eventing_native_event_free(&ev);

  /* 1. Start append on db1 with inlineProjectionCount = 1 */
  const char *append1 =
      "{\"streamId\":\"acct-1\",\"expectedVersion\":{\"noStream\":{}},\"inlineProjectionCount\":1,"
      "\"events\":[{\"eventId\":\"e-1\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"amount\":100}}}]}";
  assert(eventing_native_submit(sid, 410, OP_SQLITE_APPEND, db1,
                                (const uint8_t *)append1, (int32_t)strlen(append1),
                                0, NULL, NULL) == EVENTING_OK);

  /* Expect SQLITE_PROJ_INVOKE while db1 transaction is suspended on @async.Queue */
  assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
  assert(ev.kind == EVENTING_EVENT_SQLITE_PROJ_INVOKE);
  uint64_t tx_id = ev.aux_id;
  assert(tx_id != 0);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"projectionIndex\":0"));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"eventId\":\"e-1\""));
  eventing_native_event_free(&ev);

  /* WHILE db1 projection is paused, run append + read on db2 concurrently (must NOT stall!) */
  const char *append_db2 =
      "{\"streamId\":\"other-1\",\"expectedVersion\":{\"noStream\":{}},"
      "\"events\":[{\"eventId\":\"o-1\",\"eventType\":\"Ping\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"ok\":true}}}]}";
  submit_and_wait(sid, 411, OP_SQLITE_APPEND, db2, append_db2, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"nextExpectedVersion\":\"1\""));
  eventing_native_event_free(&ev);

  /* Sending a PostgreSQL tx op to a SQLite tx_id must return bridgeErr wrongHandleKind */
  submit_and_wait(sid, 412, OP_PG_TX_EXECUTE, tx_id,
                  "{\"rawSql\":{\"sql\":\"SELECT 1\",\"params\":[]}}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"wrongHandleKind\""));
  eventing_native_event_free(&ev);

  /* Execute SQL inside db1's paused transaction and query it back */
  submit_and_wait(sid, 413, OP_SQLITE_TX_EXECUTE, tx_id,
                  "{\"sql\":\"INSERT INTO balances (id, amount) VALUES (?, ?)\","
                  "\"params\":[{\"text\":\"acct-1\"},{\"int\":100}]}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"ok\":\"1\""));
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 414, OP_SQLITE_TX_QUERY_ONE, tx_id,
                  "{\"sql\":\"SELECT amount FROM balances WHERE id = ?\","
                  "\"params\":[{\"text\":\"acct-1\"}]}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"int64\":\"100\"") ||
         str_contains(ev.json_ptr, ev.json_len, "\"int\":100"));
  eventing_native_event_free(&ev);

  /* Complete projection with ok -> commits transaction */
  assert(eventing_native_submit(sid, 415, OP_SQLITE_PROJ_COMPLETE, tx_id,
                                (const uint8_t *)"{\"ok\":null}", 11, 0, NULL, NULL) == EVENTING_OK);

  int got_complete = 0, got_append = 0;
  for (int i = 0; i < 2; i++) {
    assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
    assert(ev.kind == EVENTING_EVENT_RESPONSE);
    if (ev.req_id == 415) {
      assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
      got_complete = 1;
    } else if (ev.req_id == 410) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"nextExpectedVersion\":\"1\""));
      got_append = 1;
    } else {
      abort();
    }
    eventing_native_event_free(&ev);
  }
  assert(got_complete && got_append);

  /* Stale tx_id must return bridgeErr handleClosed */
  submit_and_wait(sid, 416, OP_SQLITE_TX_EXECUTE, tx_id,
                  "{\"sql\":\"SELECT 1\",\"params\":[]}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"handleClosed\""));
  eventing_native_event_free(&ev);

  /* Verify projection row committed atomically */
  submit_and_wait(sid, 417, OP_SQLITE_QUERY_ONE, db1,
                  "{\"sql\":\"SELECT amount FROM balances WHERE id = ?\","
                  "\"params\":[{\"text\":\"acct-1\"}]}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"100\"") ||
         str_contains(ev.json_ptr, ev.json_len, ":100"));
  eventing_native_event_free(&ev);

  /* 2. Rollback on projection error */
  const char *append_err =
      "{\"streamId\":\"acct-2\",\"expectedVersion\":{\"noStream\":{}},\"inlineProjectionCount\":1,"
      "\"events\":[{\"eventId\":\"e-2\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"amount\":50}}}]}";
  assert(eventing_native_submit(sid, 420, OP_SQLITE_APPEND, db1,
                                (const uint8_t *)append_err, (int32_t)strlen(append_err),
                                0, NULL, NULL) == EVENTING_OK);
  assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
  assert(ev.kind == EVENTING_EVENT_SQLITE_PROJ_INVOKE);
  uint64_t tx_err = ev.aux_id;
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 421, OP_SQLITE_TX_EXECUTE, tx_err,
                  "{\"sql\":\"INSERT INTO balances (id, amount) VALUES (?, ?)\","
                  "\"params\":[{\"text\":\"acct-2\"},{\"int\":50}]}",
                  0, NULL, NULL, &ev);
  eventing_native_event_free(&ev);

  const char *fail_complete = "{\"err\":{\"storageError\":{\"reason\":\"boom-rollback\"}}}";
  assert(eventing_native_submit(sid, 422, OP_SQLITE_PROJ_COMPLETE, tx_err,
                                (const uint8_t *)fail_complete, (int32_t)strlen(fail_complete),
                                0, NULL, NULL) == EVENTING_OK);
  got_complete = 0;
  got_append = 0;
  for (int i = 0; i < 2; i++) {
    assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
    if (ev.req_id == 422) {
      got_complete = 1;
    } else if (ev.req_id == 420) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"boom-rollback\""));
      got_append = 1;
    } else {
      abort();
    }
    eventing_native_event_free(&ev);
  }
  assert(got_complete && got_append);

  /* Verify acct-2 stream AND projection row rolled back */
  submit_and_wait(sid, 423, OP_SQLITE_STREAM_VERSION, db1, "{\"streamId\":\"acct-2\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 424, OP_SQLITE_QUERY_ONE, db1,
                  "{\"sql\":\"SELECT amount FROM balances WHERE id = ?\","
                  "\"params\":[{\"text\":\"acct-2\"}]}",
                  0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  /* 3. Rollback on callback timeout (150ms) without sending OP_SQLITE_PROJ_COMPLETE */
  const char *append_to =
      "{\"streamId\":\"acct-3\",\"expectedVersion\":{\"noStream\":{}},\"inlineProjectionCount\":1,"
      "\"callbackTimeoutMs\":150,"
      "\"events\":[{\"eventId\":\"e-3\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"amount\":75}}}]}";
  assert(eventing_native_submit(sid, 430, OP_SQLITE_APPEND, db1,
                                (const uint8_t *)append_to, (int32_t)strlen(append_to),
                                0, NULL, NULL) == EVENTING_OK);
  assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
  assert(ev.kind == EVENTING_EVENT_SQLITE_PROJ_INVOKE);
  uint64_t tx_to = ev.aux_id;
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 431, OP_SQLITE_TX_EXECUTE, tx_to,
                  "{\"sql\":\"INSERT INTO balances (id, amount) VALUES (?, ?)\","
                  "\"params\":[{\"text\":\"acct-3\"},{\"int\":75}]}",
                  0, NULL, NULL, &ev);
  eventing_native_event_free(&ev);

  /* Do NOT complete tx_to; wait for timeout rollback response to req 430 */
  assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
  assert(ev.req_id == 430);
  assert(ev.kind == EVENTING_EVENT_RESPONSE);
  assert(str_contains(ev.json_ptr, ev.json_len, "timed out after 150ms"));
  eventing_native_event_free(&ev);

  /* Confirm rollback and that db1 remains completely usable after timeout */
  submit_and_wait(sid, 432, OP_SQLITE_STREAM_VERSION, db1, "{\"streamId\":\"acct-3\"}", 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "{\"ok\":null}"));
  eventing_native_event_free(&ev);

  const char *append_after =
      "{\"streamId\":\"acct-3\",\"expectedVersion\":{\"noStream\":{}},"
      "\"events\":[{\"eventId\":\"e-3b\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"amount\":80}}}]}";
  submit_and_wait(sid, 433, OP_SQLITE_APPEND, db1, append_after, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"nextExpectedVersion\":\"1\""));
  eventing_native_event_free(&ev);

  /* 4. Queued command submitted right after OP_SQLITE_PROJ_COMPLETE must receive HandleClosed (never dangle) */
  const char *append_drain =
      "{\"streamId\":\"acct-drain\",\"expectedVersion\":{\"noStream\":{}},\"inlineProjectionCount\":1,"
      "\"events\":[{\"eventId\":\"e-drain\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
      "\"payload\":{\"json\":{\"amount\":10}}}]}";
  assert(eventing_native_submit(sid, 440, OP_SQLITE_APPEND, db1,
                                (const uint8_t *)append_drain, (int32_t)strlen(append_drain),
                                0, NULL, NULL) == EVENTING_OK);
  assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
  assert(ev.kind == EVENTING_EVENT_SQLITE_PROJ_INVOKE);
  uint64_t tx_drain = ev.aux_id;
  eventing_native_event_free(&ev);

  const char *ok_done = "{\"ok\":null}";
  const char *late_sql = "{\"sql\":\"SELECT 1\",\"params\":[]}";
  assert(eventing_native_submit(sid, 441, OP_SQLITE_PROJ_COMPLETE, tx_drain,
                                (const uint8_t *)ok_done, (int32_t)strlen(ok_done),
                                0, NULL, NULL) == EVENTING_OK);
  assert(eventing_native_submit(sid, 442, OP_SQLITE_TX_EXECUTE, tx_drain,
                                (const uint8_t *)late_sql, (int32_t)strlen(late_sql),
                                0, NULL, NULL) == EVENTING_OK);
  int got_440 = 0, got_441 = 0, got_442 = 0;
  for (int i = 0; i < 3; i++) {
    assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
    if (ev.req_id == 440) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"nextExpectedVersion\":\"1\""));
      got_440 = 1;
    } else if (ev.req_id == 441) {
      got_441 = 1;
    } else if (ev.req_id == 442) {
      assert(str_contains(ev.json_ptr, ev.json_len, "\"bridgeErr\""));
      assert(str_contains(ev.json_ptr, ev.json_len, "\"handleClosed\""));
      got_442 = 1;
    } else {
      abort();
    }
    eventing_native_event_free(&ev);
  }
  assert(got_440 && got_441 && got_442);

  /* 5. Bounded closed-tx history: run 265 sequential transactions and verify oldest tx_id is evicted */
  uint64_t first_closed_tx = tx_id;
  uint64_t last_closed_tx = 0;
  for (int iter = 0; iter < 265; iter++) {
    char req_buf[256];
    snprintf(req_buf, sizeof(req_buf),
             "{\"streamId\":\"acct-bound-%d\",\"expectedVersion\":{\"noStream\":{}},\"inlineProjectionCount\":1,"
             "\"events\":[{\"eventId\":\"eb-%d\",\"eventType\":\"Deposited\",\"schemaVersion\":1,"
             "\"payload\":{\"json\":{\"amount\":1}}}]}",
             iter, iter);
    uint64_t app_req = 10000 + (uint64_t)iter * 2;
    uint64_t done_req = app_req + 1;
    assert(eventing_native_submit(sid, app_req, OP_SQLITE_APPEND, db1,
                                  (const uint8_t *)req_buf, (int32_t)strlen(req_buf),
                                  0, NULL, NULL) == EVENTING_OK);
    assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
    assert(ev.kind == EVENTING_EVENT_SQLITE_PROJ_INVOKE);
    last_closed_tx = ev.aux_id;
    eventing_native_event_free(&ev);
    assert(eventing_native_submit(sid, done_req, OP_SQLITE_PROJ_COMPLETE, last_closed_tx,
                                  (const uint8_t *)ok_done, (int32_t)strlen(ok_done),
                                  0, NULL, NULL) == EVENTING_OK);
    for (int k = 0; k < 2; k++) {
      assert(eventing_native_next_event(sid, &ev) == EVENTING_OK);
      eventing_native_event_free(&ev);
    }
  }
  /* Most recent tx_id still classified as HandleClosed */
  submit_and_wait(sid, 19001, OP_SQLITE_TX_EXECUTE, last_closed_tx, late_sql, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"handleClosed\""));
  eventing_native_event_free(&ev);
  /* Very old tx_id (> 256 tx ago) evicted from bounded ring -> InvalidHandle (zero unbounded map growth) */
  submit_and_wait(sid, 19002, OP_SQLITE_TX_EXECUTE, first_closed_tx, late_sql, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"invalidHandle\""));
  eventing_native_event_free(&ev);

  submit_and_wait(sid, 434, OP_SQLITE_CLOSE, db1, "{}", 0, NULL, NULL, &ev);
  eventing_native_event_free(&ev);
  submit_and_wait(sid, 435, OP_SQLITE_CLOSE, db2, "{}", 0, NULL, NULL, &ev);
  eventing_native_event_free(&ev);

  printf("  [PASS] test_sqlite_inline_projections_nonblocking_and_rollback\n");
}

static void test_pg_gap_step_parity(uint64_t sid) {
  const char *gap_req =
      "{"
      "\"nowMillis\":\"1000\","
      "\"policy\":{\"stallWarningThresholdMillis\":\"5000\",\"maxGapSpan\":100},"
      "\"steps\":["
      "  {"
      "    \"events\":["
      "      {\"eventId\":\"g-1\",\"streamId\":\"s-1\",\"streamVersion\":\"1\",\"globalPosition\":\"1\","
      "       \"eventType\":\"Created\",\"schemaVersion\":1,\"recordedAt\":\"1000\","
      "       \"metadata\":{\"custom\":[]},\"data\":{\"json\":{\"i\":1}}},"
      "      {\"eventId\":\"g-3\",\"streamId\":\"s-1\",\"streamVersion\":\"2\",\"globalPosition\":\"3\","
      "       \"eventType\":\"Updated\",\"schemaVersion\":1,\"recordedAt\":\"1000\","
      "       \"metadata\":{\"custom\":[]},\"data\":{\"json\":{\"i\":3}}}"
      "    ],"
      "    \"snapshot\":{\"xmin\":\"10\",\"xmax\":\"20\"}"
      "  },"
      "  {"
      "    \"nowMillis\":\"2000\","
      "    \"events\":["
      "      {\"eventId\":\"g-3\",\"streamId\":\"s-1\",\"streamVersion\":\"2\",\"globalPosition\":\"3\","
      "       \"eventType\":\"Updated\",\"schemaVersion\":1,\"recordedAt\":\"1000\","
      "       \"metadata\":{\"custom\":[]},\"data\":{\"json\":{\"i\":3}}}"
      "    ],"
      "    \"snapshot\":{\"xmin\":\"12\",\"xmax\":\"20\"}"
      "  },"
      "  {"
      "    \"nowMillis\":\"7000\","
      "    \"events\":["
      "      {\"eventId\":\"g-3\",\"streamId\":\"s-1\",\"streamVersion\":\"2\",\"globalPosition\":\"3\","
      "       \"eventType\":\"Updated\",\"schemaVersion\":1,\"recordedAt\":\"1000\","
      "       \"metadata\":{\"custom\":[]},\"data\":{\"json\":{\"i\":3}}}"
      "    ],"
      "    \"snapshot\":{\"xmin\":\"15\",\"xmax\":\"20\"}"
      "  },"
      "  {"
      "    \"nowMillis\":\"8000\","
      "    \"events\":["
      "      {\"eventId\":\"g-3\",\"streamId\":\"s-1\",\"streamVersion\":\"2\",\"globalPosition\":\"3\","
      "       \"eventType\":\"Updated\",\"schemaVersion\":1,\"recordedAt\":\"1000\","
      "       \"metadata\":{\"custom\":[]},\"data\":{\"json\":{\"i\":3}}}"
      "    ],"
      "    \"snapshot\":{\"xmin\":\"20\",\"xmax\":\"25\"}"
      "  }"
      "]"
      "}";
  eventing_event_t ev;
  submit_and_wait(sid, 500, OP_PG_GAP_STEP, 0, gap_req, 0, NULL, NULL, &ev);
  assert(str_contains(ev.json_ptr, ev.json_len, "\"delivered\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"holdingGap\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"waitingForActiveWriters\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"elapsedMs\":\"6000\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"advancedPastPermanentGap\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"from\":\"2\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"through\":\"2\""));
  assert(str_contains(ev.json_ptr, ev.json_len, "\"nextCheckpoint\":\"3\""));
  eventing_native_event_free(&ev);
  printf("  [PASS] test_pg_gap_step_parity (deliver -> hold -> stall warning -> skip permanent gap)\n");
}

int main(void) {
  printf("Running standalone C-host tests for eventing_native...\n");
  test_wire_version();

  uint64_t main_sid = eventing_native_open_session();
  assert(main_sid != 0);

  test_core_validate_primitive(main_sid);
  test_sqlite_jsonl_binary_and_custom_clock(main_sid);
  test_sqlite_inline_projections_nonblocking_and_rollback(main_sid);
  test_pg_gap_step_parity(main_sid);
  test_bridge_errors_and_isolation();
  test_multithreaded_concurrent_sessions();
  test_session_shutdown_wakeup();
  test_sigterm_not_hijacked(main_sid);

  assert(eventing_native_close_session(main_sid) == EVENTING_OK);
  printf("ALL C-HOST TESTS PASSED!\n");
  return 0;
}
