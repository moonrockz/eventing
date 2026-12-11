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

int main(void) {
  printf("Running standalone C-host tests for eventing_native...\n");
  test_wire_version();

  uint64_t main_sid = eventing_native_open_session();
  assert(main_sid != 0);

  test_core_validate_primitive(main_sid);
  test_sqlite_jsonl_binary_and_custom_clock(main_sid);
  test_bridge_errors_and_isolation();
  test_multithreaded_concurrent_sessions();
  test_session_shutdown_wakeup();
  test_sigterm_not_hijacked(main_sid);

  assert(eventing_native_close_session(main_sid) == EVENTING_OK);
  printf("ALL C-HOST TESTS PASSED!\n");
  return 0;
}
