///|
/// Server and Edge `HttpTransport` backed by `moonbitlang/async/http`.
/// Uses native sockets + TLS on `native`/`wasm` and standard Web `fetch` on `js`
/// with zero `node:*` imports.
pub struct AsyncHttpTransport {
  priv _unit : Unit
}

///|
/// Construct a default `AsyncHttpTransport`.
pub fn AsyncHttpTransport::AsyncHttpTransport() -> AsyncHttpTransport {
  { _unit: (), }
}

///|
pub impl @github.HttpTransport for AsyncHttpTransport with fn send(_self, req) {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in req.headers {
    headers[@http.CaseInsensitiveString(pair.0)] = pair.1
  }
  let (resp, data) = match req.meth {
    Get => @http.get(req.url, headers~)
    Post => @http.post(req.url, req.body.unwrap_or(""), headers~)
    Patch => @http.request(req.url, Patch, headers, req.body.unwrap_or(""))
  }
  @github.HttpResponse(status=resp.code, body=data.text())
}

///|
/// Construct a zero-CLI `@journal.Journal` talking to GitHub's Git Data REST API via
/// `AsyncHttpTransport`. Uses `MemoryQueueStore` when `queue` is omitted.
pub fn github_journal(
  branch~ : @journal.Branch,
  config~ : @github.GitHubConfig,
  queue? : &@journal.LocalQueueStore,
) -> @journal.Journal {
  let remote = @github.GitHubRemoteStore(
    config~,
    transport=AsyncHttpTransport(),
  )
  match queue {
    Some(q) =>
      @journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=q, remote~),
      )
    None =>
      @journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=@journal.MemoryQueueStore(), remote~),
      )
  }
}
