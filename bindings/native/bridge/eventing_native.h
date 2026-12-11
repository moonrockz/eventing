/*
 * Canonical C ABI for moonrockz/eventing unified native bridge (JVM Panama FFM & Scala Native).
 *
 * All six public entry points are prefixed with `eventing_native_`.
 * Both shared libraries and symbol-localized static archives export ONLY these six symbols.
 */
#ifndef EVENTING_NATIVE_H
#define EVENTING_NATIVE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) || defined(_WIN64)
#define EVENTING_API __declspec(dllexport)
#else
#define EVENTING_API __attribute__((visibility("default")))
#endif

/* Wire protocol version shared with MoonBit, TypeScript, and Scala.js bridges. */
#define EVENTING_WIRE_VERSION 1

/* Return status codes from eventing_native_* functions. */
#define EVENTING_OK 0
#define EVENTING_ERR_INVALID_ARG (-1)
#define EVENTING_ERR_SESSION_CLOSED (-2)
#define EVENTING_ERR_OOM (-3)
#define EVENTING_ERR_RUNTIME_INIT (-4)

/* Event kinds delivered via eventing_event_t.kind. */
#define EVENTING_EVENT_RESPONSE 1u
#define EVENTING_EVENT_SQLITE_PROJ_INVOKE 2u
#define EVENTING_EVENT_PG_PROJ_INVOKE 3u
#define EVENTING_EVENT_SHUTDOWN 4u

/* Operation codes passed to eventing_native_submit(..., op, ...). */

/* Core / Lifecycle (1..99) */
#define OP_CORE_VALIDATE_PRIMITIVE 1u
#define OP_HANDLE_CLOSE 2u

/* JSONL Adapter (100..199) */
#define OP_JSONL_OPEN 100u
#define OP_JSONL_CLOSE 101u
#define OP_JSONL_IS_CLOSED 102u
#define OP_JSONL_APPEND 103u
#define OP_JSONL_READ_STREAM 104u
#define OP_JSONL_READ_ALL 105u
#define OP_JSONL_STREAM_VERSION 106u
#define OP_JSONL_CHECKPOINT_LOAD 107u
#define OP_JSONL_CHECKPOINT_SAVE 108u
#define OP_JSONL_SNAPSHOT_LOAD 109u
#define OP_JSONL_SNAPSHOT_SAVE 110u

/* SQLite Adapter (200..299) */
#define OP_SQLITE_OPEN 200u
#define OP_SQLITE_CLOSE 201u
#define OP_SQLITE_IS_CLOSED 202u
#define OP_SQLITE_EXECUTE 203u
#define OP_SQLITE_QUERY 204u
#define OP_SQLITE_QUERY_ONE 205u
#define OP_SQLITE_APPEND 206u
#define OP_SQLITE_READ_STREAM 207u
#define OP_SQLITE_READ_ALL 208u
#define OP_SQLITE_STREAM_VERSION 209u
#define OP_SQLITE_CHECKPOINT_LOAD 210u
#define OP_SQLITE_CHECKPOINT_SAVE 211u
#define OP_SQLITE_SNAPSHOT_LOAD 212u
#define OP_SQLITE_SNAPSHOT_SAVE 213u
#define OP_SQLITE_TX_EXECUTE 220u
#define OP_SQLITE_TX_QUERY 221u
#define OP_SQLITE_TX_QUERY_ONE 222u
#define OP_SQLITE_PROJ_COMPLETE 223u

/* PostgreSQL Adapter (300..399) */
#define OP_PG_POOL_OPEN 300u
#define OP_PG_POOL_CLOSE 301u
#define OP_PG_POOL_STATS 302u
#define OP_PG_POOL_EXECUTE 303u
#define OP_PG_POOL_QUERY 304u
#define OP_PG_ENSURE_SCHEMA 305u
#define OP_PG_ENSURE_LAYOUT 306u
#define OP_PG_STORE_OPEN 310u
#define OP_PG_APPEND 311u
#define OP_PG_READ_STREAM 312u
#define OP_PG_READ_ALL 313u
#define OP_PG_STREAM_VERSION 314u
#define OP_PG_ARCHIVE_STREAM 315u
#define OP_PG_IS_STREAM_ARCHIVED 316u
#define OP_PG_WITH_TRANSACTION 317u
#define OP_PG_READ_ALL_WITH_SNAPSHOT 318u
#define OP_PG_GAP_STEP 319u
#define OP_PG_CHECKPOINT_LOAD 320u
#define OP_PG_CHECKPOINT_SAVE 321u
#define OP_PG_SNAPSHOT_LOAD 322u
#define OP_PG_SNAPSHOT_SAVE 323u
#define OP_PG_TX_EXECUTE 330u
#define OP_PG_TX_QUERY 331u
#define OP_PG_TX_QUERY_ONE 332u
#define OP_PG_TX_APPEND 333u
#define OP_PG_TX_LOAD_CHECKPOINT 334u
#define OP_PG_TX_SAVE_CHECKPOINT 335u
#define OP_PG_PROJ_COMPLETE 336u
#define OP_PG_LISTENER_CONNECT 340u
#define OP_PG_LISTENER_NEXT 341u
#define OP_PG_LISTENER_IS_CLOSED 342u
#define OP_PG_LISTENER_CLOSE 343u
#define OP_PG_LEADER_TRY_ACQUIRE 350u
#define OP_PG_LEASE_VERIFY_HELD 351u
#define OP_PG_LEASE_RELEASE 352u
#define OP_PG_LEASE_IS_RELEASED 353u
#define OP_PG_LEASE_CLOSE 354u

/*
 * Explicit 64-byte 10-field outbound event struct for Panama FFM MemoryLayout
 * and Scala Native CStruct10 interoperability.
 */
typedef struct {
  uint64_t session_id; /* offset 0 */
  uint64_t req_id;     /* offset 8 (or invoke_id for projection invoke events) */
  uint64_t aux_id;     /* offset 16 (tx_id for projection invoke events, else 0) */
  uint32_t kind;       /* offset 24: 1=RESPONSE, 2=SQLITE_PROJ_INVOKE, 3=PG_PROJ_INVOKE, 4=SHUTDOWN */
  int32_t json_len;    /* offset 28 */
  uint8_t *json_ptr;   /* offset 32 (C-heap owned, freed by eventing_native_event_free) */
  int32_t blob_count;  /* offset 40 */
  int32_t _pad0;       /* offset 44 (explicit 8-byte alignment padding) */
  uint8_t **blob_ptrs; /* offset 48 (C-heap array of blob_count pointers) */
  int32_t *blob_lens;  /* offset 56 (C-heap array of blob_count byte lengths) */
} eventing_event_t;    /* sizeof == 64 bytes on 64-bit platforms */

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(sizeof(void *) != 8 || sizeof(eventing_event_t) == 64,
               "eventing_event_t must be 64 bytes on 64-bit platforms");
_Static_assert(offsetof(eventing_event_t, session_id) == 0, "session_id offset");
_Static_assert(offsetof(eventing_event_t, req_id) == 8, "req_id offset");
_Static_assert(offsetof(eventing_event_t, aux_id) == 16, "aux_id offset");
_Static_assert(offsetof(eventing_event_t, kind) == 24, "kind offset");
_Static_assert(offsetof(eventing_event_t, json_len) == 28, "json_len offset");
_Static_assert(sizeof(void *) != 8 || offsetof(eventing_event_t, json_ptr) == 32, "json_ptr offset");
_Static_assert(sizeof(void *) != 8 || offsetof(eventing_event_t, blob_count) == 40, "blob_count offset");
_Static_assert(sizeof(void *) != 8 || offsetof(eventing_event_t, _pad0) == 44, "_pad0 offset");
_Static_assert(sizeof(void *) != 8 || offsetof(eventing_event_t, blob_ptrs) == 48, "blob_ptrs offset");
_Static_assert(sizeof(void *) != 8 || offsetof(eventing_event_t, blob_lens) == 56, "blob_lens offset");
#endif

/* Open an isolated runtime session (spawning the MoonBit runtime thread once if needed).
 * Returns a non-zero session_id on success, or 0 on error. */
EVENTING_API uint64_t eventing_native_open_session(void);

/* Close a session, releasing its owned handles asynchronously and waking blocked
 * eventing_native_next_event waiters with EVENTING_EVENT_SHUTDOWN. Idempotent. */
EVENTING_API int32_t eventing_native_close_session(uint64_t session_id);

/* Return the wire protocol version (always EVENTING_WIRE_VERSION == 1). */
EVENTING_API int32_t eventing_native_wire_version(void);

/* Submit a request into the MoonBit runtime actor.
 * Deep-copies json_ptr and all blob_ptrs[i] before returning; caller memory may be freed immediately. */
EVENTING_API int32_t eventing_native_submit(
    uint64_t session_id,
    uint64_t req_id,
    uint32_t op,
    uint64_t handle_id,
    const uint8_t *json_ptr,
    int32_t json_len,
    int32_t blob_count,
    const uint8_t *const *blob_ptrs,
    const int32_t *blob_lens);

/* Block until the next outbound event for session_id is available, copying its fields into out_event.
 * Caller must release owned buffers via eventing_native_event_free(out_event). */
EVENTING_API int32_t eventing_native_next_event(uint64_t session_id, eventing_event_t *out_event);

/* Release C-heap buffers owned by an eventing_event_t populated by eventing_native_next_event. */
EVENTING_API void eventing_native_event_free(eventing_event_t *event);

#ifdef __cplusplus
}
#endif

#endif /* EVENTING_NATIVE_H */
