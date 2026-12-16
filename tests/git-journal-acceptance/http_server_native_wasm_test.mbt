///|
async fn with_local_github_http(
  fake : Ref[@conformance.FakeGitHubServer],
  run : async (@github.GitHubApiBase) -> Unit,
) -> Unit {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr.port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      server.run_forever((req, reader, conn) => {
        let meth = match req.meth {
          Get => "GET"
          Post => "POST"
          Patch => "PATCH"
          _ => "OTHER"
        }
        let auth = req.headers.get(@http.CaseInsensitiveString("authorization"))
        let body_text = reader.read_all().text()
        let body : String? = if body_text.is_empty() {
          None
        } else {
          Some(body_text)
        }
        let (status, resp_body) = fake.val.handle(meth, req.path, auth, body)
        let resp_headers : Map[@http.CaseInsensitiveString, String] = Map([])
        resp_headers[@http.CaseInsensitiveString("content-type")] = "application/json"
        conn
        ..send_response(status, "OK", extra_headers=resp_headers)
        ..write(resp_body)
        .end_response()
      })
    })
    run(@github.GitHubApiBase("http://127.0.0.1:\{port}"))
  })
}
