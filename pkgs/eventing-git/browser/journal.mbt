///|
pub using @browser_core {
  type BrowserCachedRemoteStore,
  type BrowserChannelName,
  type BrowserDbName,
  type BrowserJournalConfig,
  type BrowserQueueStore,
  type BrowserStoreError,
  type CallbackBrowserQueueDb,
  type CallbackHttpTransport,
  type InMemoryBrowserQueueDb,
  type QueueNotification,
  trait BrowserQueueDb,
}

///|
/// Browser offline-first Git journal combining IndexedDB queue/object persistence,
/// optional `BroadcastChannel` cross-tab notifications, and GitHub Git Data REST
/// synchronization over Web `fetch` (zero `node:*` imports).
pub struct BrowserGitJournal {
  priv inner : @journal.Journal
  priv db : IndexedDbQueueDb
  priv notifier : BrowserBroadcastNotifier
  priv config : BrowserJournalConfig
}

///|
/// Open a `BrowserGitJournal` backed by IndexedDB, optional `BroadcastChannel`, and
/// `GitHubRemoteStore` over `AsyncHttpTransport` (Web `fetch`).
pub async fn BrowserGitJournal::open(
  branch~ : @journal.Branch,
  config~ : BrowserJournalConfig,
  env~ : BrowserIdbEnv = BrowserIdbEnv::global(),
) -> BrowserGitJournal {
  BrowserGitJournal::open_with_transport(
    branch~,
    config~,
    transport=@github_http.AsyncHttpTransport(),
    env~,
  )
}

///|
/// Open a `BrowserGitJournal` with an explicit `HttpTransport` (useful for custom proxies
/// or deterministic browser tests).
pub async fn BrowserGitJournal::open_with_transport(
  branch~ : @journal.Branch,
  config~ : BrowserJournalConfig,
  transport~ : &@github.HttpTransport,
  env~ : BrowserIdbEnv = BrowserIdbEnv::global(),
) -> BrowserGitJournal {
  let db = IndexedDbQueueDb::open(database=config.database(), env~)
  let notifier = BrowserBroadcastNotifier::new(
    config.database(),
    branch,
    config.broadcast_channel(),
  )
  let queue = BrowserQueueStore(db, database=config.database(), branch~, on_commit=notif => {
    notifier.publish(notif)
  })
  let remote = BrowserCachedRemoteStore(
    db~,
    inner=@github.GitHubRemoteStore(config=config.github(), transport~),
  )
  let inner = @journal.Journal::with_backend(
    branch,
    @journal.SplitGitBackend(queue~, remote~),
  )
  { inner, db, notifier, config, }
}

///|
/// Return the underlying portable `@journal.Journal`.
pub fn BrowserGitJournal::as_core(self : BrowserGitJournal) -> @journal.Journal {
  self.inner
}

///|
/// Return the configured journal branch.
pub fn BrowserGitJournal::branch(self : BrowserGitJournal) -> @journal.Branch {
  self.inner.branch()
}

///|
/// Return the configured IndexedDB database name.
pub fn BrowserGitJournal::database(self : BrowserGitJournal) -> BrowserDbName {
  self.config.database()
}

///|
/// Return whether this journal handle has been closed (explicitly or via `versionchange`).
pub fn BrowserGitJournal::is_closed(self : BrowserGitJournal) -> Bool {
  BrowserQueueDb::is_closed(self.db)
}

///|
/// Close the underlying IndexedDB connection and disconnect `BroadcastChannel` listeners.
pub fn BrowserGitJournal::close(self : BrowserGitJournal) -> Unit {
  self.notifier.close()
  BrowserQueueDb::close(self.db)
}

///|
/// Subscribe to cross-tab `QueueNotification` events for this journal's database and branch.
/// Returns an idempotent unsubscribe callback.
pub fn BrowserGitJournal::subscribe(
  self : BrowserGitJournal,
  on_change : (QueueNotification) -> Unit,
) -> () -> Unit {
  if self.is_closed() {
    return () => ()
  }
  self.notifier.subscribe(on_change)
}

///|
/// Read the last published revision observed by this browser without network access.
pub async fn BrowserGitJournal::published(
  self : BrowserGitJournal,
) -> @journal.Revision {
  self.inner.published()
}

///|
/// Read every unacknowledged proposal in local acceptance order.
pub async fn BrowserGitJournal::pending(
  self : BrowserGitJournal,
) -> ReadOnlyArray[@journal.Batch] {
  self.inner.pending()
}

///|
/// Read a local stream with its pending proposals without network access.
pub async fn BrowserGitJournal::preview(
  self : BrowserGitJournal,
  stream : @eventing.StreamId,
) -> ReadOnlyArray[@journal.Entry] {
  self.inner.preview(stream)
}

///|
/// Record a complete proposal offline into IndexedDB.
pub async fn BrowserGitJournal::append(
  self : BrowserGitJournal,
  batch : @journal.Batch,
) -> @journal.Receipt {
  self.inner.append(batch)
}

///|
/// Capture a local queue before network I/O.
pub async fn BrowserGitJournal::prepare(
  self : BrowserGitJournal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision raise = (
    _,
    _,
  ) => RejectReplay,
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> @journal.Publication {
  self.inner.prepare(replay~, archives~)
}

///|
/// Reconcile and publish pending proposals to GitHub over Web `fetch`.
pub async fn BrowserGitJournal::sync(
  self : BrowserGitJournal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision raise = (
    _,
    _,
  ) => RejectReplay,
  attempts~ : @journal.Attempts = @journal.Attempts::default(),
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> @journal.SyncResult {
  self.inner.sync(replay~, attempts~, archives~)
}
