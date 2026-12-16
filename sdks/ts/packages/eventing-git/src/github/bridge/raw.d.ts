import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export type RawReplayCallback = (
  batchReply: BridgeReply,
  seenReply: BridgeReply,
) => string;

export declare function gh_parse_owner(json: string): BridgeReply;
export declare function gh_parse_repo(json: string): BridgeReply;
export declare function gh_parse_token(json: string): BridgeReply;
export declare function gh_parse_api_base(json: string): BridgeReply;
export declare function gh_parse_branch(json: string): BridgeReply;
export declare function gh_parse_attempts(json: string): BridgeReply;
export declare function gh_parse_batch_id(json: string): BridgeReply;
export declare function gh_parse_batch(
  json: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function gh_parse_cursor(json: string): BridgeReply;
export declare function gh_prefix_empty(): BridgeReply;
export declare function gh_cursor_start(): BridgeReply;
export declare function gh_journal_open(json: string): BridgeReply;
export declare function gh_journal_append(
  handle: OpaqueHandle,
  json: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function gh_journal_published(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gh_journal_pending(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gh_journal_preview(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function gh_journal_scan(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function gh_journal_prepare(
  handle: OpaqueHandle,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
export declare function gh_publication_push(
  pubHandle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function gh_journal_sync(
  handle: OpaqueHandle,
  json: string,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
