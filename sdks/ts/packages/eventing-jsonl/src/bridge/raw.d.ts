import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export declare function jsonl_parse_primitive(
  kind: string,
  inputJson: string,
): BridgeReply;
export declare function jsonl_open(
  configJson: string,
): Promise<BridgeReply<OpaqueHandle<"JsonlStore">>>;
export declare function jsonl_set_clock(
  handle: OpaqueHandle<"JsonlStore">,
  millisStr: string,
): BridgeReply;
export declare function jsonl_append(
  handle: OpaqueHandle<"JsonlStore">,
  requestJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function jsonl_read_stream(
  handle: OpaqueHandle<"JsonlStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function jsonl_read_all(
  handle: OpaqueHandle<"JsonlStore">,
  requestJson: string,
): Promise<BridgeReply>;
export declare function jsonl_stream_version(
  handle: OpaqueHandle<"JsonlStore">,
  streamId: string,
): Promise<BridgeReply>;
export declare function jsonl_checkpoint_load(
  handle: OpaqueHandle<"JsonlStore">,
  projectionName: string,
): Promise<BridgeReply>;
export declare function jsonl_checkpoint_save(
  handle: OpaqueHandle<"JsonlStore">,
  projectionName: string,
  positionStr: string,
): Promise<BridgeReply>;
export declare function jsonl_snapshot_load(
  handle: OpaqueHandle<"JsonlStore">,
  streamId: string,
): Promise<BridgeReply>;
export declare function jsonl_snapshot_save(
  handle: OpaqueHandle<"JsonlStore">,
  snapshotJson: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function jsonl_close(
  handle: OpaqueHandle<"JsonlStore">,
): Promise<BridgeReply>;
export declare function jsonl_is_closed(
  handle: OpaqueHandle<"JsonlStore">,
): BridgeReply;
