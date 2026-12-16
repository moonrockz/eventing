import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";

export type RawReplayCallback = (
  batchReply: BridgeReply,
  seenReply: BridgeReply,
) => string;

export declare function git_parse_branch(json: string): BridgeReply;
export declare function git_parse_attempts(json: string): BridgeReply;
export declare function git_parse_batch_id(json: string): BridgeReply;
export declare function git_parse_batch(
  json: string,
  blobs: readonly Uint8Array[],
): BridgeReply;
export declare function git_parse_cursor(json: string): BridgeReply;
export declare function git_parse_github_owner(json: string): BridgeReply;
export declare function git_parse_github_repo(json: string): BridgeReply;
export declare function git_parse_github_token(json: string): BridgeReply;
export declare function git_parse_github_api_base(json: string): BridgeReply;
export declare function git_parse_queue_dir(json: string): BridgeReply;
export declare function git_prefix_empty(): BridgeReply;
export declare function git_cursor_start(): BridgeReply;
export declare function git_remote_in_memory(): BridgeReply;
export declare function git_journal_open(json: string): BridgeReply;
export declare function git_journal_github(json: string): BridgeReply;
export declare function git_journal_in_memory(
  remoteHandle: OpaqueHandle,
  json: string,
): BridgeReply;
export declare function git_journal_append(
  handle: OpaqueHandle,
  json: string,
  blobs: readonly Uint8Array[],
): Promise<BridgeReply>;
export declare function git_journal_published(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function git_journal_pending(
  handle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function git_journal_preview(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function git_journal_scan(
  handle: OpaqueHandle,
  json: string,
): Promise<BridgeReply>;
export declare function git_journal_prepare(
  handle: OpaqueHandle,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
export declare function git_publication_push(
  pubHandle: OpaqueHandle,
): Promise<BridgeReply>;
export declare function git_journal_sync(
  handle: OpaqueHandle,
  json: string,
  replay: RawReplayCallback | undefined,
  hasReplay: boolean,
): Promise<BridgeReply>;
