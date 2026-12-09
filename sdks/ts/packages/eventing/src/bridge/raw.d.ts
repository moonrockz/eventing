export interface RawBridgeReply<H = never> {
  readonly wireVersion: 1;
  readonly json: string;
  readonly blobs: readonly Uint8Array[];
  readonly handle?: H;
}

export interface RawOpaqueHandle<K extends string = string> {
  readonly __kind: K;
  readonly __inner: unknown;
}

export declare function version(): string;
export declare function parse_primitive(
  kind: string,
  inputJson: string,
): RawBridgeReply;
export declare function timestamp_add_millis(
  baseMillisStr: string,
  deltaMillisStr: string,
): RawBridgeReply;
export declare function expected_version_matches(
  requestJson: string,
): RawBridgeReply;
export declare function snapshot_policy_should_snapshot(
  requestJson: string,
): RawBridgeReply;

export declare function in_memory_event_store_new(
  clockMode: string,
  initialMillisStr: string,
): RawBridgeReply<RawOpaqueHandle<"InMemoryEventStore">>;
export declare function in_memory_event_store_set_clock(
  handle: RawOpaqueHandle<"InMemoryEventStore">,
  millisStr: string,
): RawBridgeReply;
export declare function in_memory_event_store_append(
  handle: RawOpaqueHandle<"InMemoryEventStore">,
  requestJson: string,
  blobs: readonly Uint8Array[],
): RawBridgeReply;
export declare function in_memory_event_store_read_stream(
  handle: RawOpaqueHandle<"InMemoryEventStore">,
  requestJson: string,
): RawBridgeReply;
export declare function in_memory_event_store_read_all(
  handle: RawOpaqueHandle<"InMemoryEventStore">,
  requestJson: string,
): RawBridgeReply;
export declare function in_memory_event_store_stream_version(
  handle: RawOpaqueHandle<"InMemoryEventStore">,
  streamId: string,
): RawBridgeReply;

export declare function in_memory_checkpoint_store_new(): RawBridgeReply<
  RawOpaqueHandle<"InMemoryCheckpointStore">
>;
export declare function in_memory_checkpoint_store_load(
  handle: RawOpaqueHandle<"InMemoryCheckpointStore">,
  projectionName: string,
): RawBridgeReply;
export declare function in_memory_checkpoint_store_save(
  handle: RawOpaqueHandle<"InMemoryCheckpointStore">,
  projectionName: string,
  positionStr: string,
): RawBridgeReply;

export declare function in_memory_snapshot_store_new(): RawBridgeReply<
  RawOpaqueHandle<"InMemorySnapshotStore">
>;
export declare function in_memory_snapshot_store_load(
  handle: RawOpaqueHandle<"InMemorySnapshotStore">,
  streamId: string,
): RawBridgeReply;
export declare function in_memory_snapshot_store_save(
  handle: RawOpaqueHandle<"InMemorySnapshotStore">,
  snapshotJson: string,
  blobs: readonly Uint8Array[],
): RawBridgeReply;
