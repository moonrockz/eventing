import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export type RawReplayCallback = (
  batchReply: BridgeReply,
  seenReply: BridgeReply,
) => string;

export type RawSubscribeCallback = (notificationReply: BridgeReply) => void;

export interface RawBrowserIdbEnvInput {
  readonly indexedDB: unknown;
  readonly IDBKeyRange?: unknown;
}

export declare function gb_parse_db_name(json: string): BridgeReply;
export declare function gb_parse_channel_name(json: string): BridgeReply;
export declare function gb_parse_owner(json: string): BridgeReply;
export declare function gb_parse_repo(json: string): BridgeReply;
export declare function gb_parse_token(json: string): BridgeReply;
export declare function gb_parse_api_base(json: string): BridgeReply;
export declare function gb_parse_branch(json: string): BridgeReply;
export declare function gb_parse_attempts(json: string): BridgeReply;
export declare function gb_parse_batch_id(json: string): BridgeReply;
export declare function gb_parse_batch(
  json: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function gb_parse_cursor(json: string): BridgeReply;
export declare function gb_prefix_empty(): BridgeReply;
export declare function gb_cursor_start(): BridgeReply;
export declare function gb_env_global(): BridgeReply;
export declare function gb_env_unavailable(): BridgeReply;
export declare function gb_env_custom(raw: RawBrowserIdbEnvInput): BridgeReply;
export declare function gb_journal_open(
  json: string,
  envHandle: OpaqueHandle | undefined,
  hasEnv: boolean,
): Promise<BridgeReply>;
export declare function gb_journal_append(
  handle: OpaqueHandle,
  json: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function gb_journal_published(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gb_journal_pending(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gb_journal_preview(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function gb_journal_scan(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function gb_journal_prepare(
  handle: OpaqueHandle,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
export declare function gb_publication_push(
  pubHandle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gb_journal_sync(
  handle: OpaqueHandle,
  json: string,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
export declare function gb_journal_subscribe(
  handle: OpaqueHandle,
  cb: RawSubscribeCallback,
): BridgeReply;
export declare function gb_unsubscribe(unsubHandle: OpaqueHandle): BridgeReply;
export declare function gb_journal_close(handle: OpaqueHandle): BridgeReply;
export declare function gb_journal_is_closed(handle: OpaqueHandle): BridgeReply;
