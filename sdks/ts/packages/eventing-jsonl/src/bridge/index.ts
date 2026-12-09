import * as raw from "./raw.js";

export const WIRE_VERSION = 1 as const;

export const jsonlBridge = {
  wireVersion: WIRE_VERSION,
  parsePrimitive: raw.jsonl_parse_primitive,
  open: raw.jsonl_open,
  setClock: raw.jsonl_set_clock,
  append: raw.jsonl_append,
  readStream: raw.jsonl_read_stream,
  readAll: raw.jsonl_read_all,
  streamVersion: raw.jsonl_stream_version,
  checkpointLoad: raw.jsonl_checkpoint_load,
  checkpointSave: raw.jsonl_checkpoint_save,
  snapshotLoad: raw.jsonl_snapshot_load,
  snapshotSave: raw.jsonl_snapshot_save,
  close: raw.jsonl_close,
  isClosed: raw.jsonl_is_closed,
} as const;
