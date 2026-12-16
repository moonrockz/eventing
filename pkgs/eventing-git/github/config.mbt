///|
/// Typed validation errors for GitHub REST backend configuration.
/// Never carries secret token text.
#derive(Eq, Debug)
pub(all) suberror GitHubError {
  InvalidOwner(String)
  InvalidRepo(String)
  InvalidToken
  InvalidApiBase(String)
  InvalidUserAgent(String)
}

///|
/// Validated GitHub organization or user login (`1..=39` ASCII alphanumerics and `-`,
/// no leading/trailing `-`, no consecutive `--`).
#derive(Eq, Compare, Hash, Debug)
pub struct GitHubOwner {
  priv value : String
}

///|
/// Parse a validated GitHub repository owner name.
pub fn GitHubOwner::GitHubOwner(text : String) -> GitHubOwner raise GitHubError {
  let len = text.length()
  guard len >= 1 &&
    len <= 39 &&
    text[0] != '-' &&
    text[len - 1] != '-' &&
    !text.contains("--") &&
    text.iter().all(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '-')) else {
    raise InvalidOwner(text)
  }
  { value: text, }
}

///|
/// Return the validated owner string.
pub fn GitHubOwner::as_string(self : GitHubOwner) -> String {
  self.value
}

///|
/// Validated GitHub repository name (`1..=100` ASCII alphanumerics, `.`, `-`, `_`; not `.` or `..`).
#derive(Eq, Compare, Hash, Debug)
pub struct GitHubRepo {
  priv value : String
}

///|
/// Parse a validated GitHub repository name.
pub fn GitHubRepo::GitHubRepo(text : String) -> GitHubRepo raise GitHubError {
  let len = text.length()
  guard len >= 1 &&
    len <= 100 &&
    text != "." &&
    text != ".." &&
    text
    .iter()
    .all(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '.' | '-' | '_')) else {
    raise InvalidRepo(text)
  }
  { value: text, }
}

///|
/// Return the validated repository name string.
pub fn GitHubRepo::as_string(self : GitHubRepo) -> String {
  self.value
}

///|
/// Opaque GitHub API bearer token. `Debug` always redacts the secret value.
#derive(Eq)
pub struct GitHubToken {
  priv secret : String
}

///|
/// Parse a non-empty GitHub bearer token free of whitespace and control characters.
pub fn GitHubToken::GitHubToken(text : String) -> GitHubToken raise GitHubError {
  guard !text.is_empty() &&
    text.length() <= 4096 &&
    text.iter().all(c => c.to_int() >= 0x21 && c.to_int() <= 0x7e) else {
    raise InvalidToken
  }
  { secret: text, }
}

///|
/// Format the HTTP `Authorization` header value (`Bearer <token>`).
pub fn GitHubToken::authorization_header(self : GitHubToken) -> String {
  "Bearer " + self.secret
}

///|
pub impl @debug.Debug for GitHubToken with fn to_repr(_) {
  @debug.Repr::literal("GitHubToken(<redacted>)")
}

///|
/// Validated GitHub REST API base URL without trailing slash, embedded credentials, query, or fragment.
#derive(Eq, Compare, Hash, Debug)
pub struct GitHubApiBase {
  priv value : String
}

///|
fn is_valid_api_base(text : String) -> Bool {
  if text.is_empty() || text.length() > 512 {
    return false
  }
  if text.has_suffix("/") ||
    text.contains("?") ||
    text.contains("#") ||
    text.contains("@") {
    return false
  }
  if !text.iter().all(c => c.to_int() >= 0x21 && c.to_int() <= 0x7e) {
    return false
  }
  if text.has_prefix("https://") {
    let rest = text[8:].to_owned()
    return !rest.is_empty() && !rest.has_prefix("/")
  }
  if text.has_prefix("http://127.0.0.1") {
    let rest = text[16:].to_owned()
    return rest.is_empty() || rest.has_prefix(":") || rest.has_prefix("/")
  }
  if text.has_prefix("http://localhost") {
    let rest = text[16:].to_owned()
    return rest.is_empty() || rest.has_prefix(":") || rest.has_prefix("/")
  }
  if text.has_prefix("http://[::1]") {
    let rest = text[12:].to_owned()
    return rest.is_empty() || rest.has_prefix(":") || rest.has_prefix("/")
  }
  false
}

///|
/// Parse a GitHub API base URL (`https://...` or loopback `http://127.0.0.1` / `http://localhost`).
pub fn GitHubApiBase::GitHubApiBase(
  text : String,
) -> GitHubApiBase raise GitHubError {
  guard is_valid_api_base(text) else { raise InvalidApiBase(text) }
  { value: text, }
}

///|
/// Return the public GitHub REST API base (`https://api.github.com`).
pub fn GitHubApiBase::default() -> GitHubApiBase {
  { value: "https://api.github.com", }
}

///|
/// Return the validated API base URL string.
pub fn GitHubApiBase::as_string(self : GitHubApiBase) -> String {
  self.value
}

///|
/// Immutable configuration for `GitHubRemoteStore`. `Debug` always redacts the token.
#derive(Eq)
pub struct GitHubConfig {
  priv owner : GitHubOwner
  priv repo : GitHubRepo
  priv token : GitHubToken
  priv api_base : GitHubApiBase
  priv user_agent : String
}

///|
/// Construct a validated `GitHubConfig`.
pub fn GitHubConfig::GitHubConfig(
  owner~ : GitHubOwner,
  repo~ : GitHubRepo,
  token~ : GitHubToken,
  api_base~ : GitHubApiBase = GitHubApiBase::default(),
  user_agent~ : String = "moonrockz-eventing-git",
) -> GitHubConfig raise GitHubError {
  guard !user_agent.is_empty() &&
    user_agent.length() <= 128 &&
    user_agent.iter().all(c => c.to_int() >= 0x20 && c.to_int() <= 0x7e) else {
    raise InvalidUserAgent(user_agent)
  }
  { owner, repo, token, api_base, user_agent, }
}

///|
pub fn GitHubConfig::owner(self : GitHubConfig) -> GitHubOwner {
  self.owner
}

///|
pub fn GitHubConfig::repo(self : GitHubConfig) -> GitHubRepo {
  self.repo
}

///|
pub fn GitHubConfig::token(self : GitHubConfig) -> GitHubToken {
  self.token
}

///|
pub fn GitHubConfig::api_base(self : GitHubConfig) -> GitHubApiBase {
  self.api_base
}

///|
pub fn GitHubConfig::user_agent(self : GitHubConfig) -> String {
  self.user_agent
}

///|
pub fn GitHubConfig::repo_url(self : GitHubConfig, suffix : String) -> String {
  "\{self.api_base.as_string()}/repos/\{self.owner.as_string()}/\{self.repo.as_string()}\{suffix}"
}

///|
pub impl @debug.Debug for GitHubConfig with fn to_repr(self) {
  @debug.Repr::record({
    "owner": @debug.Repr(self.owner),
    "repo": @debug.Repr(self.repo),
    "token": @debug.Repr(self.token),
    "api_base": @debug.Repr(self.api_base),
    "user_agent": @debug.Repr(self.user_agent),
  })
}
