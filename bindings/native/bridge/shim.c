/*
 * Cross-platform C shim for moonrockz/eventing unified native bridge.
 *
 * Responsibilities:
 * - Spawns one dedicated MoonBit runtime daemon thread (`moonbit-eventing-rt`) with a 4 MB stack.
 * - Implements `ExternalEventLoop` wakeup via a single mutex + condition variable + `wakeup_pending`
 *   flag (zero OS pipes on Unix and Windows; non-blocking `poll(Some(0))`).
 * - Isolates outbound events per session (`eventing_native_open_session` / `close_session`) with
 *   zero foreign-thread managed upcalls.
 * - Deep-copies all ingress JSON and binary sidecar blobs before `eventing_native_submit` returns.
 */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _POSIX_C_SOURCE 200809L
#endif

#include "eventing_native.h"
#include <moonbit.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#if defined(__linux__)
#include <sys/prctl.h>
#endif
#endif

/* Internal-only op-code emitted by eventing_native_close_session to release handles on the
 * MoonBit runtime thread. Never accepted from external eventing_native_submit calls. */
#define OP_INTERNAL_SESSION_CLOSE 0xFFFFFFFEu

/* Minimum stack size (4 MiB) for the dedicated MoonBit runtime thread. */
#define EVENTING_RT_STACK_SIZE (4u * 1024u * 1024u)

/* Exported by MoonBit (`ffi.mbt` `#export_name("eventing_mbt_actor_entry")`). */
extern void eventing_mbt_actor_entry(void);

/* -------------------------------------------------------------------------
 * Cross-platform synchronization helpers
 * ------------------------------------------------------------------------- */
#if defined(_WIN32)
typedef CRITICAL_SECTION ev_mutex_t;
typedef CONDITION_VARIABLE ev_cond_t;

static void ev_mutex_init(ev_mutex_t *m) { InitializeCriticalSection(m); }
static void ev_mutex_destroy(ev_mutex_t *m) { DeleteCriticalSection(m); }
static void ev_mutex_lock(ev_mutex_t *m) { EnterCriticalSection(m); }
static void ev_mutex_unlock(ev_mutex_t *m) { LeaveCriticalSection(m); }

static void ev_cond_init(ev_cond_t *c) { InitializeConditionVariable(c); }
static void ev_cond_destroy(ev_cond_t *c) { (void)c; }
static void ev_cond_signal(ev_cond_t *c) { WakeConditionVariable(c); }
static void ev_cond_broadcast(ev_cond_t *c) { WakeAllConditionVariable(c); }
static void ev_cond_wait(ev_cond_t *c, ev_mutex_t *m) {
  SleepConditionVariableCS(c, m, INFINITE);
}
#else
typedef pthread_mutex_t ev_mutex_t;
typedef pthread_cond_t ev_cond_t;

static void ev_mutex_init(ev_mutex_t *m) { pthread_mutex_init(m, NULL); }
static void ev_mutex_destroy(ev_mutex_t *m) { pthread_mutex_destroy(m); }
static void ev_mutex_lock(ev_mutex_t *m) { pthread_mutex_lock(m); }
static void ev_mutex_unlock(ev_mutex_t *m) { pthread_mutex_unlock(m); }

static void ev_cond_init_monotonic(ev_cond_t *c) {
#if !defined(__APPLE__) && defined(CLOCK_MONOTONIC)
  pthread_condattr_t attr;
  pthread_condattr_init(&attr);
  pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
  pthread_cond_init(c, &attr);
  pthread_condattr_destroy(&attr);
#else
  pthread_cond_init(c, NULL);
#endif
}

static void ev_cond_init(ev_cond_t *c) { pthread_cond_init(c, NULL); }
static void ev_cond_destroy(ev_cond_t *c) { pthread_cond_destroy(c); }
static void ev_cond_signal(ev_cond_t *c) { pthread_cond_signal(c); }
static void ev_cond_broadcast(ev_cond_t *c) { pthread_cond_broadcast(c); }
static void ev_cond_wait(ev_cond_t *c, ev_mutex_t *m) { pthread_cond_wait(c, m); }
#endif

/* -------------------------------------------------------------------------
 * Inbound / Outbound queue node structures (C-heap owned)
 * ------------------------------------------------------------------------- */
typedef struct inbound_node {
  uint64_t session_id;
  uint64_t req_id;
  uint32_t op;
  uint64_t handle_id;
  uint8_t *json_ptr;
  int32_t json_len;
  int32_t blob_count;
  uint8_t **blob_ptrs;
  int32_t *blob_lens;
  struct inbound_node *next;
} inbound_node_t;

typedef struct outbound_node {
  eventing_event_t ev;
  struct outbound_node *next;
} outbound_node_t;

typedef struct session_entry {
  uint64_t session_id;
  int closed;
  int ref_count;
  ev_mutex_t mu;
  ev_cond_t cv;
  outbound_node_t *out_head;
  outbound_node_t *out_tail;
  struct session_entry *next;
} session_entry_t;

static void free_inbound_node(inbound_node_t *node) {
  if (!node) return;
  free(node->json_ptr);
  if (node->blob_ptrs) {
    for (int32_t i = 0; i < node->blob_count; i++) {
      free(node->blob_ptrs[i]);
    }
    free(node->blob_ptrs);
  }
  free(node->blob_lens);
  free(node);
}

static void free_event_fields(eventing_event_t *ev) {
  if (!ev) return;
  free(ev->json_ptr);
  if (ev->blob_ptrs) {
    for (int32_t i = 0; i < ev->blob_count; i++) {
      free(ev->blob_ptrs[i]);
    }
    free(ev->blob_ptrs);
  }
  free(ev->blob_lens);
  memset(ev, 0, sizeof(*ev));
}

static void free_outbound_node(outbound_node_t *node) {
  if (!node) return;
  free_event_fields(&node->ev);
  free(node);
}

/* -------------------------------------------------------------------------
 * Global runtime state
 * ------------------------------------------------------------------------- */
static ev_mutex_t g_loop_mu;
static ev_cond_t g_loop_cv;
static int g_wakeup_pending = 0;
static inbound_node_t *g_inbound_head = NULL;
static inbound_node_t *g_inbound_tail = NULL;

static ev_mutex_t g_sessions_mu;
static session_entry_t *g_sessions = NULL;
static uint64_t g_next_session_id = 0;

#if defined(_WIN32)
static volatile LONG g_runtime_started = 0;
static inline int runtime_is_started(void) {
  return InterlockedCompareExchange(&g_runtime_started, 0, 0) != 0;
}
static inline void runtime_mark_started(void) {
  InterlockedExchange(&g_runtime_started, 1);
}
#else
static _Atomic int g_runtime_started = 0;
static inline int runtime_is_started(void) {
  return atomic_load_explicit(&g_runtime_started, memory_order_acquire) != 0;
}
static inline void runtime_mark_started(void) {
  atomic_store_explicit(&g_runtime_started, 1, memory_order_release);
}
#endif
static int g_runtime_init_failed = 0;

/* Single-threaded scratch state owned exclusively by moonbit-eventing-rt. */
static inbound_node_t *g_cur_inbound = NULL;
static outbound_node_t *g_cur_outbound = NULL;

#if defined(_WIN32)
static INIT_ONCE g_init_once = INIT_ONCE_STATIC_INIT;

static DWORD WINAPI runtime_thread_main(LPVOID arg) {
  (void)arg;
  moonbit_init();
  eventing_mbt_actor_entry();
  return 0;
}

static BOOL CALLBACK init_runtime_once(PINIT_ONCE once, PVOID param, PVOID *ctx) {
  (void)once;
  (void)param;
  (void)ctx;
  ev_mutex_init(&g_loop_mu);
  ev_cond_init(&g_loop_cv);
  ev_mutex_init(&g_sessions_mu);
  HANDLE h = CreateThread(NULL, EVENTING_RT_STACK_SIZE, runtime_thread_main, NULL, 0, NULL);
  if (h == NULL) {
    g_runtime_init_failed = 1;
    return TRUE;
  }
  CloseHandle(h);
  runtime_mark_started();
  return TRUE;
}

static int ensure_runtime_started(void) {
  InitOnceExecuteOnce(&g_init_once, init_runtime_once, NULL, NULL);
  return g_runtime_init_failed ? EVENTING_ERR_RUNTIME_INIT : EVENTING_OK;
}
#else
static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;

static void *runtime_thread_main(void *arg) {
  (void)arg;
#if defined(__linux__)
  prctl(PR_SET_NAME, "eventing-rt", 0, 0, 0);
#elif defined(__APPLE__)
  pthread_setname_np("moonbit-eventing-rt");
#endif
  moonbit_init();
  eventing_mbt_actor_entry();
  return NULL;
}

static void init_runtime_once(void) {
  ev_mutex_init(&g_loop_mu);
  ev_cond_init_monotonic(&g_loop_cv);
  ev_mutex_init(&g_sessions_mu);

  pthread_attr_t attr;
  if (pthread_attr_init(&attr) != 0) {
    g_runtime_init_failed = 1;
    return;
  }
  pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&attr, (size_t)EVENTING_RT_STACK_SIZE);

  pthread_t tid;
  int rc = pthread_create(&tid, &attr, runtime_thread_main, NULL);
  pthread_attr_destroy(&attr);
  if (rc != 0) {
    g_runtime_init_failed = 1;
    return;
  }
  runtime_mark_started();
}

static int ensure_runtime_started(void) {
  pthread_once(&g_init_once, init_runtime_once);
  return g_runtime_init_failed ? EVENTING_ERR_RUNTIME_INIT : EVENTING_OK;
}
#endif

/* -------------------------------------------------------------------------
 * Session lookup / ref-counting helpers
 * ------------------------------------------------------------------------- */
static session_entry_t *retain_session(uint64_t session_id, int require_open) {
  ev_mutex_lock(&g_sessions_mu);
  session_entry_t *cur = g_sessions;
  while (cur != NULL) {
    if (cur->session_id == session_id) {
      if (require_open && cur->closed) {
        ev_mutex_unlock(&g_sessions_mu);
        return NULL;
      }
      cur->ref_count += 1;
      ev_mutex_unlock(&g_sessions_mu);
      return cur;
    }
    cur = cur->next;
  }
  ev_mutex_unlock(&g_sessions_mu);
  return NULL;
}

static void destroy_session_unlocked(session_entry_t *s) {
  outbound_node_t *cur = s->out_head;
  while (cur != NULL) {
    outbound_node_t *next = cur->next;
    free_outbound_node(cur);
    cur = next;
  }
  ev_cond_destroy(&s->cv);
  ev_mutex_destroy(&s->mu);
  free(s);
}

static void release_session(session_entry_t *s) {
  if (!s) return;
  int should_free = 0;
  ev_mutex_lock(&g_sessions_mu);
  s->ref_count -= 1;
  if (s->ref_count <= 0) {
    should_free = 1;
  }
  ev_mutex_unlock(&g_sessions_mu);
  if (should_free) {
    destroy_session_unlocked(s);
  }
}

static void push_inbound_node(inbound_node_t *node) {
  ev_mutex_lock(&g_loop_mu);
  node->next = NULL;
  if (g_inbound_tail != NULL) {
    g_inbound_tail->next = node;
    g_inbound_tail = node;
  } else {
    g_inbound_head = node;
    g_inbound_tail = node;
  }
  g_wakeup_pending = 1;
  ev_cond_signal(&g_loop_cv);
  ev_mutex_unlock(&g_loop_mu);
}

static void push_outbound_to_session(session_entry_t *s, outbound_node_t *node) {
  ev_mutex_lock(&s->mu);
  if (s->closed && node->ev.kind != EVENTING_EVENT_SHUTDOWN) {
    ev_mutex_unlock(&s->mu);
    free_outbound_node(node);
    return;
  }
  node->next = NULL;
  if (s->out_tail != NULL) {
    s->out_tail->next = node;
    s->out_tail = node;
  } else {
    s->out_head = node;
    s->out_tail = node;
  }
  ev_cond_signal(&s->cv);
  ev_mutex_unlock(&s->mu);
}

/* -------------------------------------------------------------------------
 * Public C ABI (the ONLY 6 exported symbols)
 * ------------------------------------------------------------------------- */
EVENTING_API int32_t eventing_native_wire_version(void) {
  return EVENTING_WIRE_VERSION;
}

EVENTING_API uint64_t eventing_native_open_session(void) {
  if (ensure_runtime_started() != EVENTING_OK) {
    return 0;
  }
  session_entry_t *s = (session_entry_t *)calloc(1, sizeof(session_entry_t));
  if (!s) return 0;
  ev_mutex_init(&s->mu);
  ev_cond_init(&s->cv);
  s->closed = 0;
  s->ref_count = 1;

  ev_mutex_lock(&g_sessions_mu);
  g_next_session_id += 1;
  uint64_t sid = g_next_session_id;
  s->session_id = sid;
  s->next = g_sessions;
  g_sessions = s;
  ev_mutex_unlock(&g_sessions_mu);
  return sid;
}

EVENTING_API int32_t eventing_native_close_session(uint64_t session_id) {
  if (!runtime_is_started() || session_id == 0) {
    return EVENTING_ERR_SESSION_CLOSED;
  }
  session_entry_t *found = NULL;
  uint64_t max_issued = 0;

  ev_mutex_lock(&g_sessions_mu);
  max_issued = g_next_session_id;
  session_entry_t **prev_next = &g_sessions;
  while (*prev_next != NULL) {
    if ((*prev_next)->session_id == session_id) {
      found = *prev_next;
      *prev_next = found->next;
      found->next = NULL;
      break;
    }
    prev_next = &((*prev_next)->next);
  }
  ev_mutex_unlock(&g_sessions_mu);

  if (!found) {
    /* Idempotent close if this session_id was previously opened and closed. */
    if (session_id <= max_issued) {
      return EVENTING_OK;
    }
    return EVENTING_ERR_SESSION_CLOSED;
  }

  outbound_node_t *shutdown_node = (outbound_node_t *)calloc(1, sizeof(outbound_node_t));
  ev_mutex_lock(&found->mu);
  found->closed = 1;
  if (shutdown_node != NULL) {
    shutdown_node->ev.session_id = session_id;
    shutdown_node->ev.req_id = 0;
    shutdown_node->ev.aux_id = 0;
    shutdown_node->ev.kind = EVENTING_EVENT_SHUTDOWN;
    shutdown_node->next = NULL;
    if (found->out_tail != NULL) {
      found->out_tail->next = shutdown_node;
      found->out_tail = shutdown_node;
    } else {
      found->out_head = shutdown_node;
      found->out_tail = shutdown_node;
    }
  }
  ev_cond_broadcast(&found->cv);
  ev_mutex_unlock(&found->mu);

  /* Notify MoonBit actor thread asynchronously to release all handles owned by session_id. */
  inbound_node_t *cleanup = (inbound_node_t *)calloc(1, sizeof(inbound_node_t));
  if (cleanup != NULL) {
    cleanup->session_id = session_id;
    cleanup->req_id = 0;
    cleanup->op = OP_INTERNAL_SESSION_CLOSE;
    cleanup->handle_id = 0;
    push_inbound_node(cleanup);
  }

  release_session(found);
  return EVENTING_OK;
}

EVENTING_API int32_t eventing_native_submit(
    uint64_t session_id,
    uint64_t req_id,
    uint32_t op,
    uint64_t handle_id,
    const uint8_t *json_ptr,
    int32_t json_len,
    int32_t blob_count,
    const uint8_t *const *blob_ptrs,
    const int32_t *blob_lens) {
  if (!runtime_is_started() || session_id == 0) {
    return EVENTING_ERR_SESSION_CLOSED;
  }
  if (op == OP_INTERNAL_SESSION_CLOSE) {
    return EVENTING_ERR_INVALID_ARG;
  }
  if (json_len < 0 || (json_len > 0 && json_ptr == NULL)) {
    return EVENTING_ERR_INVALID_ARG;
  }
  if (blob_count < 0 || (blob_count > 0 && (blob_ptrs == NULL || blob_lens == NULL))) {
    return EVENTING_ERR_INVALID_ARG;
  }
  for (int32_t i = 0; i < blob_count; i++) {
    if (blob_lens[i] < 0 || (blob_lens[i] > 0 && blob_ptrs[i] == NULL)) {
      return EVENTING_ERR_INVALID_ARG;
    }
  }

  session_entry_t *s = retain_session(session_id, 1);
  if (!s) {
    return EVENTING_ERR_SESSION_CLOSED;
  }

  inbound_node_t *node = (inbound_node_t *)calloc(1, sizeof(inbound_node_t));
  if (!node) {
    release_session(s);
    return EVENTING_ERR_OOM;
  }
  node->session_id = session_id;
  node->req_id = req_id;
  node->op = op;
  node->handle_id = handle_id;
  node->json_len = json_len;
  node->blob_count = blob_count;

  if (json_len > 0) {
    node->json_ptr = (uint8_t *)malloc((size_t)json_len);
    if (!node->json_ptr) {
      free_inbound_node(node);
      release_session(s);
      return EVENTING_ERR_OOM;
    }
    memcpy(node->json_ptr, json_ptr, (size_t)json_len);
  }

  if (blob_count > 0) {
    node->blob_ptrs = (uint8_t **)calloc((size_t)blob_count, sizeof(uint8_t *));
    node->blob_lens = (int32_t *)calloc((size_t)blob_count, sizeof(int32_t));
    if (!node->blob_ptrs || !node->blob_lens) {
      free_inbound_node(node);
      release_session(s);
      return EVENTING_ERR_OOM;
    }
    for (int32_t i = 0; i < blob_count; i++) {
      int32_t blen = blob_lens[i];
      node->blob_lens[i] = blen;
      if (blen > 0) {
        node->blob_ptrs[i] = (uint8_t *)malloc((size_t)blen);
        if (!node->blob_ptrs[i]) {
          free_inbound_node(node);
          release_session(s);
          return EVENTING_ERR_OOM;
        }
        memcpy(node->blob_ptrs[i], blob_ptrs[i], (size_t)blen);
      }
    }
  }

  push_inbound_node(node);
  release_session(s);
  return EVENTING_OK;
}

EVENTING_API int32_t eventing_native_next_event(uint64_t session_id, eventing_event_t *out_event) {
  if (!out_event) {
    return EVENTING_ERR_INVALID_ARG;
  }
  memset(out_event, 0, sizeof(*out_event));
  if (!runtime_is_started() || session_id == 0) {
    return EVENTING_ERR_SESSION_CLOSED;
  }

  session_entry_t *s = retain_session(session_id, 0);
  if (!s) {
    return EVENTING_ERR_SESSION_CLOSED;
  }

  ev_mutex_lock(&s->mu);
  while (s->out_head == NULL && !s->closed) {
    ev_cond_wait(&s->cv, &s->mu);
  }
  if (s->out_head != NULL) {
    outbound_node_t *node = s->out_head;
    s->out_head = node->next;
    if (s->out_head == NULL) {
      s->out_tail = NULL;
    }
    ev_mutex_unlock(&s->mu);
    *out_event = node->ev;
    free(node);
    release_session(s);
    return EVENTING_OK;
  }
  ev_mutex_unlock(&s->mu);
  release_session(s);
  return EVENTING_ERR_SESSION_CLOSED;
}

EVENTING_API void eventing_native_event_free(eventing_event_t *event) {
  free_event_fields(event);
}

/* -------------------------------------------------------------------------
 * Internal C <-> MoonBit FFI helpers (hidden by exports.* scripts)
 * ------------------------------------------------------------------------- */

/* Wakeup callback invoked from MoonBit's foreign I/O waiter thread.
 * MUST NOT perform any MoonBit RC operation. */
void eventing_shim_wakeup_loop(void) {
  ev_mutex_lock(&g_loop_mu);
  g_wakeup_pending = 1;
  ev_cond_signal(&g_loop_cv);
  ev_mutex_unlock(&g_loop_mu);
}

/* ExternalEventLoop::poll(timeout?) backing wait function.
 * timeout_ms == 0: non-blocking check.
 * timeout_ms <  0: wait indefinitely until wakeup_pending or inbound work.
 * timeout_ms >  0: wait up to timeout_ms milliseconds using monotonic clock.
 * Returns 1 if inbound host requests are queued, else 0. Never fails. */
int32_t eventing_shim_wait_loop(int32_t timeout_ms) {
  ev_mutex_lock(&g_loop_mu);
  if (timeout_ms == 0) {
    g_wakeup_pending = 0;
    int32_t has_inbound = (g_inbound_head != NULL) ? 1 : 0;
    ev_mutex_unlock(&g_loop_mu);
    return has_inbound;
  }

  if (!g_wakeup_pending && g_inbound_head == NULL) {
    if (timeout_ms < 0) {
      while (!g_wakeup_pending && g_inbound_head == NULL) {
        ev_cond_wait(&g_loop_cv, &g_loop_mu);
      }
    } else {
#if defined(_WIN32)
      ULONGLONG start = GetTickCount64();
      ULONGLONG target = start + (ULONGLONG)timeout_ms;
      while (!g_wakeup_pending && g_inbound_head == NULL) {
        ULONGLONG now = GetTickCount64();
        if (now >= target) break;
        DWORD rem = (DWORD)(target - now);
        if (!SleepConditionVariableCS(&g_loop_cv, &g_loop_mu, rem)) {
          if (GetLastError() == ERROR_TIMEOUT) break;
        }
      }
#elif defined(__APPLE__)
      struct timespec rel;
      rel.tv_sec = (time_t)(timeout_ms / 1000);
      rel.tv_nsec = (long)((timeout_ms % 1000) * 1000000L);
      pthread_cond_timedwait_relative_np(&g_loop_cv, &g_loop_mu, &rel);
#else
      struct timespec deadline;
      clock_gettime(CLOCK_MONOTONIC, &deadline);
      int64_t add_ns = (int64_t)(timeout_ms % 1000) * 1000000LL;
      int64_t total_ns = (int64_t)deadline.tv_nsec + add_ns;
      deadline.tv_sec += (time_t)(timeout_ms / 1000) + (time_t)(total_ns / 1000000000LL);
      deadline.tv_nsec = (long)(total_ns % 1000000000LL);
      while (!g_wakeup_pending && g_inbound_head == NULL) {
        int rc = pthread_cond_timedwait(&g_loop_cv, &g_loop_mu, &deadline);
        if (rc == ETIMEDOUT) break;
      }
#endif
    }
  }

  g_wakeup_pending = 0;
  int32_t has_inbound = (g_inbound_head != NULL) ? 1 : 0;
  ev_mutex_unlock(&g_loop_mu);
  return has_inbound;
}

int32_t eventing_shim_pop_inbound(void) {
  if (g_cur_inbound != NULL) {
    free_inbound_node(g_cur_inbound);
    g_cur_inbound = NULL;
  }
  ev_mutex_lock(&g_loop_mu);
  inbound_node_t *node = g_inbound_head;
  if (node != NULL) {
    g_inbound_head = node->next;
    if (g_inbound_head == NULL) {
      g_inbound_tail = NULL;
    }
    node->next = NULL;
  }
  ev_mutex_unlock(&g_loop_mu);
  g_cur_inbound = node;
  return (node != NULL) ? 1 : 0;
}

uint64_t eventing_shim_cur_session_id(void) {
  return g_cur_inbound ? g_cur_inbound->session_id : 0;
}

uint64_t eventing_shim_cur_req_id(void) {
  return g_cur_inbound ? g_cur_inbound->req_id : 0;
}

uint32_t eventing_shim_cur_op(void) {
  return g_cur_inbound ? g_cur_inbound->op : 0;
}

uint64_t eventing_shim_cur_handle_id(void) {
  return g_cur_inbound ? g_cur_inbound->handle_id : 0;
}

moonbit_bytes_t eventing_shim_cur_json_bytes(void) {
  if (!g_cur_inbound || g_cur_inbound->json_len <= 0 || !g_cur_inbound->json_ptr) {
    return moonbit_make_bytes_raw(0);
  }
  int32_t len = g_cur_inbound->json_len;
  moonbit_bytes_t out = moonbit_make_bytes_raw(len);
  memcpy(out, g_cur_inbound->json_ptr, (size_t)len);
  return out;
}

int32_t eventing_shim_cur_blob_count(void) {
  return g_cur_inbound ? g_cur_inbound->blob_count : 0;
}

moonbit_bytes_t eventing_shim_cur_blob_bytes(int32_t idx) {
  if (!g_cur_inbound || idx < 0 || idx >= g_cur_inbound->blob_count) {
    return moonbit_make_bytes_raw(0);
  }
  int32_t len = g_cur_inbound->blob_lens[idx];
  if (len <= 0 || !g_cur_inbound->blob_ptrs[idx]) {
    return moonbit_make_bytes_raw(0);
  }
  moonbit_bytes_t out = moonbit_make_bytes_raw(len);
  memcpy(out, g_cur_inbound->blob_ptrs[idx], (size_t)len);
  return out;
}

void eventing_shim_cur_free(void) {
  if (g_cur_inbound != NULL) {
    free_inbound_node(g_cur_inbound);
    g_cur_inbound = NULL;
  }
}

void eventing_shim_out_begin(
    uint64_t session_id,
    uint64_t req_id,
    uint64_t aux_id,
    uint32_t kind,
    const uint8_t *json_bytes,
    int32_t json_len,
    int32_t blob_count) {
  if (g_cur_outbound != NULL) {
    free_outbound_node(g_cur_outbound);
    g_cur_outbound = NULL;
  }
  outbound_node_t *node = (outbound_node_t *)calloc(1, sizeof(outbound_node_t));
  if (!node) {
    fprintf(stderr, "eventing_native: out of memory allocating outbound reply (session=%llu req=%llu)\n",
            (unsigned long long)session_id, (unsigned long long)req_id);
    return;
  }
  node->ev.session_id = session_id;
  node->ev.req_id = req_id;
  node->ev.aux_id = aux_id;
  node->ev.kind = kind;
  node->ev.json_len = (json_len > 0) ? json_len : 0;
  node->ev.blob_count = (blob_count > 0) ? blob_count : 0;

  if (json_len > 0 && json_bytes != NULL) {
    node->ev.json_ptr = (uint8_t *)malloc((size_t)json_len);
    if (node->ev.json_ptr) {
      memcpy(node->ev.json_ptr, json_bytes, (size_t)json_len);
    } else {
      node->ev.json_len = 0;
    }
  }
  if (blob_count > 0) {
    node->ev.blob_ptrs = (uint8_t **)calloc((size_t)blob_count, sizeof(uint8_t *));
    node->ev.blob_lens = (int32_t *)calloc((size_t)blob_count, sizeof(int32_t));
    if (!node->ev.blob_ptrs || !node->ev.blob_lens) {
      free(node->ev.blob_ptrs);
      free(node->ev.blob_lens);
      node->ev.blob_ptrs = NULL;
      node->ev.blob_lens = NULL;
      node->ev.blob_count = 0;
    }
  }
  g_cur_outbound = node;
}

void eventing_shim_out_set_blob(int32_t idx, const uint8_t *blob_bytes, int32_t blob_len) {
  if (!g_cur_outbound || idx < 0 || idx >= g_cur_outbound->ev.blob_count) {
    return;
  }
  if (blob_len <= 0 || blob_bytes == NULL) {
    g_cur_outbound->ev.blob_ptrs[idx] = NULL;
    g_cur_outbound->ev.blob_lens[idx] = 0;
    return;
  }
  uint8_t *copy = (uint8_t *)malloc((size_t)blob_len);
  if (!copy) return;
  memcpy(copy, blob_bytes, (size_t)blob_len);
  g_cur_outbound->ev.blob_ptrs[idx] = copy;
  g_cur_outbound->ev.blob_lens[idx] = blob_len;
}

void eventing_shim_out_commit(void) {
  outbound_node_t *node = g_cur_outbound;
  g_cur_outbound = NULL;
  if (!node) return;
  session_entry_t *s = retain_session(node->ev.session_id, 1);
  if (!s) {
    free_outbound_node(node);
    return;
  }
  push_outbound_to_session(s, node);
  release_session(s);
}

int64_t eventing_shim_now_epoch_millis(void) {
#if defined(_WIN32)
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER uli;
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  /* Windows FILETIME epoch is 1601-01-01; Unix epoch is 1970-01-01. */
  const uint64_t EPOCH_DIFF_100NS = 116444736000000000ULL;
  if (uli.QuadPart < EPOCH_DIFF_100NS) return 0;
  return (int64_t)((uli.QuadPart - EPOCH_DIFF_100NS) / 10000ULL);
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
  int64_t ms = (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
  return ms < 0 ? 0 : ms;
#endif
}
