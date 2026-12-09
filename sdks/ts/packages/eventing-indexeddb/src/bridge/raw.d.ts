import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export type RawIdbEnvSpec =
  | { readonly kind: "global" }
  | { readonly kind: "unavailable" }
  | {
      readonly kind: "custom";
      readonly indexedDB: unknown;
      readonly IDBKeyRange: unknown;
    };

export type RawSyncCallback = (
  argJson: string,
  argBlobs: readonly Uint8Array[],
) => { readonly json: string; readonly blobs?: readonly Uint8Array[] };

export declare function idb_parse_primitive(
  kind: string,
  inputJson: string,
): BridgeReply;
export declare function idb_open(
  configJson: string,
  envSpec: RawIdbEnvSpec,
): Promise<BridgeReply<OpaqueHandle<"IndexedDbStore">>>;
export declare function idb_set_clock(
  handle: OpaqueHandle<"IndexedDbStore">,
  millisStr: string,
): BridgeReply;
export declare function idb_append(
  handle: OpaqueHandle<"IndexedDbStore">,
  requestJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function idb_read_stream(
  handle: OpaqueHandle<"IndexedDbStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function idb_read_all(
  handle: OpaqueHandle<"IndexedDbStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function idb_stream_version(
  handle: OpaqueHandle<"IndexedDbStore">,
  streamId: string,
): Promise<BridgeReply>;
export declare function idb_checkpoint_load(
  handle: OpaqueHandle<"IndexedDbStore">,
  projectionName: string,
): Promise<BridgeReply>;
export declare function idb_checkpoint_save(
  handle: OpaqueHandle<"IndexedDbStore">,
  projectionName: string,
  positionStr: string,
): Promise<BridgeReply>;
export declare function idb_snapshot_load(
  handle: OpaqueHandle<"IndexedDbStore">,
  streamId: string,
): Promise<BridgeReply>;
export declare function idb_snapshot_save(
  handle: OpaqueHandle<"IndexedDbStore">,
  snapshotJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function idb_with_inline_projection(
  handle: OpaqueHandle<"IndexedDbStore">,
  keysToReadCb: RawSyncCallback,
  projectCb: RawSyncCallback,
): BridgeReply<OpaqueHandle<"IndexedDbStore">>;
export declare function idb_read_projection(
  handle: OpaqueHandle<"IndexedDbStore">,
  storeName: string,
  key: string,
): Promise<BridgeReply>;
export declare function idb_subscribe(
  handle: OpaqueHandle<"IndexedDbStore">,
  listener: (noteJson: string) => void,
): BridgeReply<OpaqueHandle<"IdbSubscription">>;
export declare function idb_unsubscribe(
  handle: OpaqueHandle<"IdbSubscription">,
): BridgeReply;
export declare function idb_close(
  handle: OpaqueHandle<"IndexedDbStore">,
): BridgeReply;
export declare function idb_is_closed(
  handle: OpaqueHandle<"IndexedDbStore">,
): BridgeReply;
export declare function idb_close_reason(
  handle: OpaqueHandle<"IndexedDbStore">,
): BridgeReply;
export declare function idb_is_broadcast_available(
  handle: OpaqueHandle<"IndexedDbStore">,
): BridgeReply;
