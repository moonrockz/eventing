///|
#external
priv type JsHttpServer

///|
#external
priv type JsHttpResponseObj

///|
extern "js" fn js_make_http_resp(
  status : Int32,
  body : String,
) -> JsHttpResponseObj =
  #|(status, body) => ({ status: status | 0, body })

///|
extern "js" fn js_http_server_port(server : JsHttpServer) -> Int32 =
  #|(s) => s.port | 0

///|
extern "js" fn js_start_http_server(
  handler : (String, String, String, String) -> JsHttpResponseObj,
) -> @js_async.Promise[JsHttpServer] =
  #|async (handler) => {
  #|  const http = await import("node:http");
  #|  const server = http.createServer((req, res) => {
  #|    const chunks = [];
  #|    req.on("data", (c) => chunks.push(c));
  #|    req.on("end", () => {
  #|      const body = Buffer.concat(chunks).toString("utf8");
  #|      const auth = typeof req.headers.authorization === "string" ? req.headers.authorization : "";
  #|      const out = handler(req.method || "GET", req.url || "/", auth, body);
  #|      res.writeHead(out.status, { "content-type": "application/json" });
  #|      res.end(out.body);
  #|    });
  #|  });
  #|  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  #|  const addr = server.address();
  #|  return { server, port: addr.port };
  #|}

///|
extern "js" fn js_close_http_server_sync(server : JsHttpServer) -> Unit =
  #|(s) => {
  #|  try {
  #|    if (typeof s.server.closeAllConnections === "function") s.server.closeAllConnections();
  #|    s.server.close();
  #|  } catch (_) {}
  #|}

///|
async fn with_local_github_http(
  fake : Ref[@conformance.FakeGitHubServer],
  run : async (@github.GitHubApiBase) -> Unit,
) -> Unit {
  let srv = @js_async.Promise::wait(
    js_start_http_server((meth, url, auth_raw, body_raw) => {
      let auth : String? = if auth_raw.is_empty() {
        None
      } else {
        Some(auth_raw)
      }
      let body : String? = if body_raw.is_empty() {
        None
      } else {
        Some(body_raw)
      }
      let (status, resp_body) = fake.val.handle(meth, url, auth, body)
      js_make_http_resp(status, resp_body)
    }),
  )
  defer js_close_http_server_sync(srv)
  let port = js_http_server_port(srv)
  run(@github.GitHubApiBase("http://127.0.0.1:\{port}"))
}
