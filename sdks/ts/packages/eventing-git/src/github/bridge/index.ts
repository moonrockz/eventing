import * as raw from "./raw.js";

export const WIRE_VERSION = 1 as const;

export const gitHubBridge = {
  wireVersion: WIRE_VERSION,
  parseOwner: raw.gh_parse_owner,
  parseRepo: raw.gh_parse_repo,
  parseToken: raw.gh_parse_token,
  parseApiBase: raw.gh_parse_api_base,
  parseBranch: raw.gh_parse_branch,
  parseAttempts: raw.gh_parse_attempts,
  parseBatchId: raw.gh_parse_batch_id,
  parseBatch: raw.gh_parse_batch,
  parseCursor: raw.gh_parse_cursor,
  prefixEmpty: raw.gh_prefix_empty,
  cursorStart: raw.gh_cursor_start,
  journalOpen: raw.gh_journal_open,
  journalAppend: raw.gh_journal_append,
  journalPublished: raw.gh_journal_published,
  journalPending: raw.gh_journal_pending,
  journalPreview: raw.gh_journal_preview,
  journalScan: raw.gh_journal_scan,
  journalPrepare: raw.gh_journal_prepare,
  publicationPush: raw.gh_publication_push,
  journalSync: raw.gh_journal_sync,
} as const;
