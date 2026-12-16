import * as raw from "./raw.js";

export const WIRE_VERSION = 1 as const;

export const gitBridge = {
  wireVersion: WIRE_VERSION,
  parseBranch: raw.git_parse_branch,
  parseAttempts: raw.git_parse_attempts,
  parseBatchId: raw.git_parse_batch_id,
  parseBatch: raw.git_parse_batch,
  parseCursor: raw.git_parse_cursor,
  parseGitHubOwner: raw.git_parse_github_owner,
  parseGitHubRepo: raw.git_parse_github_repo,
  parseGitHubToken: raw.git_parse_github_token,
  parseGitHubApiBase: raw.git_parse_github_api_base,
  parseQueueDir: raw.git_parse_queue_dir,
  prefixEmpty: raw.git_prefix_empty,
  cursorStart: raw.git_cursor_start,
  remoteInMemory: raw.git_remote_in_memory,
  journalOpen: raw.git_journal_open,
  journalGitHub: raw.git_journal_github,
  journalInMemory: raw.git_journal_in_memory,
  journalAppend: raw.git_journal_append,
  journalPublished: raw.git_journal_published,
  journalPending: raw.git_journal_pending,
  journalPreview: raw.git_journal_preview,
  journalScan: raw.git_journal_scan,
  journalPrepare: raw.git_journal_prepare,
  publicationPush: raw.git_publication_push,
  journalSync: raw.git_journal_sync,
} as const;
