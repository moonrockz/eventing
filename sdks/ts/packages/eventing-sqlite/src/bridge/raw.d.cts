import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export type RawSqliteTxCallback = (
  txHandle: OpaqueHandle<"SqliteTransaction">,
  eventsJson: string,
  blobs: readonly Uint8Array[],
) => { readonly json: string };

export declare function sqlite_parse_primitive(
  kind: string,
  inputJson: string,
): BridgeReply;
export declare function sqlite_open(
  configJson: string,
): Promise<BridgeReply<OpaqueHandle<"SqliteDatabase">>>;
export declare function sqlite_set_clock(
  handle: OpaqueHandle<"SqliteDatabase">,
  millisStr: string,
): BridgeReply;
export declare function sqlite_event_store(
  handle: OpaqueHandle<"SqliteDatabase">,
): BridgeReply<OpaqueHandle<"SqliteEventStore">>;
export declare function sqlite_with_inline_projection(
  handle: OpaqueHandle<"SqliteEventStore">,
  projectionCb: RawSqliteTxCallback,
): BridgeReply<OpaqueHandle<"SqliteEventStore">>;
export declare function sqlite_tx_execute(
  txHandle: OpaqueHandle<"SqliteTransaction">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function sqlite_tx_query(
  txHandle: OpaqueHandle<"SqliteTransaction">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function sqlite_tx_query_one(
  txHandle: OpaqueHandle<"SqliteTransaction">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function sqlite_append(
  handle: OpaqueHandle<"SqliteEventStore">,
  requestJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function sqlite_read_stream(
  handle: OpaqueHandle<"SqliteEventStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function sqlite_read_all(
  handle: OpaqueHandle<"SqliteEventStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function sqlite_stream_version(
  handle: OpaqueHandle<"SqliteEventStore">,
  streamId: string,
): Promise<BridgeReply>;
export declare function sqlite_checkpoint_load(
  handle: OpaqueHandle<"SqliteDatabase">,
  projectionName: string,
): Promise<BridgeReply>;
export declare function sqlite_checkpoint_save(
  handle: OpaqueHandle<"SqliteDatabase">,
  projectionName: string,
  positionStr: string,
): Promise<BridgeReply>;
export declare function sqlite_snapshot_load(
  handle: OpaqueHandle<"SqliteDatabase">,
  streamId: string,
): Promise<BridgeReply>;
export declare function sqlite_snapshot_save(
  handle: OpaqueHandle<"SqliteDatabase">,
  snapshotJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function sqlite_execute(
  handle: OpaqueHandle<"SqliteDatabase">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function sqlite_query(
  handle: OpaqueHandle<"SqliteDatabase">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function sqlite_query_one(
  handle: OpaqueHandle<"SqliteDatabase">,
  sql: string,
  paramsJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function sqlite_close(
  handle: OpaqueHandle<"SqliteDatabase">,
): Promise<BridgeReply>;
export declare function sqlite_is_closed(
  handle: OpaqueHandle<"SqliteDatabase">,
): BridgeReply;
