import * as raw from "./raw.js";

export const WIRE_VERSION = 1 as const;
export type { RawIdbEnvSpec, RawSyncCallback } from "./raw.js";

export const indexedDbBridge = {
  wireVersion: WIRE_VERSION,
  parsePrimitive: raw.idb_parse_primitive,
  open: raw.idb_open,
  setClock: raw.idb_set_clock,
  append: raw.idb_append,
  readStream: raw.idb_read_stream,
  readAll: raw.idb_read_all,
  streamVersion: raw.idb_stream_version,
  checkpointLoad: raw.idb_checkpoint_load,
  checkpointSave: raw.idb_checkpoint_save,
  snapshotLoad: raw.idb_snapshot_load,
  snapshotSave: raw.idb_snapshot_save,
  withInlineProjection: raw.idb_with_inline_projection,
  readProjection: raw.idb_read_projection,
  subscribe: raw.idb_subscribe,
  unsubscribe: raw.idb_unsubscribe,
  close: raw.idb_close,
  isClosed: raw.idb_is_closed,
  closeReason: raw.idb_close_reason,
  isBroadcastAvailable: raw.idb_is_broadcast_available,
} as const;
