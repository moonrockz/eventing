///|
/// HTTP methods required by the GitHub Git Data REST API.
#derive(Eq, Debug)
pub(all) enum HttpMethod {
  Get
  Post
  Patch
}

///|
/// Immutable HTTP request value passed to `HttpTransport::send`.
/// `Debug` redacts any `Authorization` header.
#derive(Eq)
pub struct HttpRequest {
  meth : HttpMethod
  url : String
  headers : ReadOnlyArray[(String, String)]
  body : String?
}

///|
/// Construct an immutable `HttpRequest`.
pub fn HttpRequest::HttpRequest(
  meth~ : HttpMethod,
  url~ : String,
  headers~ : ArrayView[(String, String)] = [],
  body? : String,
) -> HttpRequest {
  { meth, url, headers: ReadOnlyArray::from_array(headers.to_owned()), body, }
}

///|
pub impl @debug.Debug for HttpRequest with fn to_repr(self) {
  let redacted : Array[(String, String)] = []
  for pair in self.headers {
    if pair.0.to_lower() == "authorization" {
      redacted.push((pair.0, "<redacted>"))
    } else {
      redacted.push(pair)
    }
  }
  @debug.Repr::record({
    "meth": @debug.Repr(self.meth),
    "url": @debug.Repr(self.url),
    "headers": @debug.Repr(redacted),
    "body": @debug.Repr(self.body),
  })
}

///|
/// Immutable HTTP response returned by `HttpTransport::send`.
#derive(Eq, Debug)
pub struct HttpResponse {
  status : Int32
  body : String
}

///|
/// Construct an immutable `HttpResponse`.
pub fn HttpResponse::HttpResponse(
  status~ : Int32,
  body~ : String,
) -> HttpResponse {
  { status, body, }
}

///|
/// Four-target open async HTTP transport port used by `GitHubRemoteStore`.
/// Implementations must never include request `Authorization` tokens in raised errors.
pub(open) trait HttpTransport {
  async fn send(Self, HttpRequest) -> HttpResponse
}
