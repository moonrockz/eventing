import * as raw from "./raw.js";

export const WIRE_VERSION = 1 as const;

export type BridgeReply<H = never> = raw.RawBridgeReply<H>;
export type OpaqueHandle<K extends string = string> = raw.RawOpaqueHandle<K>;

export const coreBridge = {
  wireVersion: WIRE_VERSION,
  version: raw.version,
  parsePrimitive: raw.parse_primitive,
  timestampAddMillis: raw.timestamp_add_millis,
  expectedVersionMatches: raw.expected_version_matches,
  snapshotPolicyShouldSnapshot: raw.snapshot_policy_should_snapshot,
  inMemoryEventStoreNew: raw.in_memory_event_store_new,
  inMemoryEventStoreSetClock: raw.in_memory_event_store_set_clock,
  inMemoryEventStoreAppend: raw.in_memory_event_store_append,
  inMemoryEventStoreReadStream: raw.in_memory_event_store_read_stream,
  inMemoryEventStoreReadAll: raw.in_memory_event_store_read_all,
  inMemoryEventStoreStreamVersion: raw.in_memory_event_store_stream_version,
  inMemoryCheckpointStoreNew: raw.in_memory_checkpoint_store_new,
  inMemoryCheckpointStoreLoad: raw.in_memory_checkpoint_store_load,
  inMemoryCheckpointStoreSave: raw.in_memory_checkpoint_store_save,
  inMemorySnapshotStoreNew: raw.in_memory_snapshot_store_new,
  inMemorySnapshotStoreLoad: raw.in_memory_snapshot_store_load,
  inMemorySnapshotStoreSave: raw.in_memory_snapshot_store_save,
} as const;

export {
  ClockWriteCoordinator,
  decodeAppendResultWire,
  decodeCodecErrorWire,
  decodeEventStoreErrorWire,
  decodeExpectedVersionWire,
  decodeMetadataWire,
  decodePayloadWire,
  decodeSnapshotWire,
  decodeStoredEventWire,
  encodeEventStoreErrorWire,
  encodeExpectedVersionWire,
  encodeMetadataWire,
  encodePayloadWire,
  encodeProposedEventWire,
  encodeReadAllOptionsWire,
  encodeReadStreamOptionsWire,
  encodeSnapshotWire,
  inspectClock,
  sampleClockSafely,
} from "../models.js";
