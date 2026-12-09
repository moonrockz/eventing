import { createRequire } from "node:module";
import type * as RawSqliteModule from "./raw.cjs";

const require = createRequire(import.meta.url);
const raw = require("./raw.cjs") as typeof RawSqliteModule;

export const WIRE_VERSION = 1 as const;
export type { RawSqliteTxCallback } from "./raw.cjs";

export const sqliteBridge = {
  wireVersion: WIRE_VERSION,
  parsePrimitive: raw.sqlite_parse_primitive,
  open: raw.sqlite_open,
  setClock: raw.sqlite_set_clock,
  eventStore: raw.sqlite_event_store,
  withInlineProjection: raw.sqlite_with_inline_projection,
  txExecute: raw.sqlite_tx_execute,
  txQuery: raw.sqlite_tx_query,
  txQueryOne: raw.sqlite_tx_query_one,
  append: raw.sqlite_append,
  readStream: raw.sqlite_read_stream,
  readAll: raw.sqlite_read_all,
  streamVersion: raw.sqlite_stream_version,
  checkpointLoad: raw.sqlite_checkpoint_load,
  checkpointSave: raw.sqlite_checkpoint_save,
  snapshotLoad: raw.sqlite_snapshot_load,
  snapshotSave: raw.sqlite_snapshot_save,
  execute: raw.sqlite_execute,
  query: raw.sqlite_query,
  queryOne: raw.sqlite_query_one,
  close: raw.sqlite_close,
  isClosed: raw.sqlite_is_closed,
} as const;
