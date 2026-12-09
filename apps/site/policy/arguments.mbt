///|
/// The fixed CLI rules reported by ArgumentError.
#derive(Debug)
pub enum ArgumentRule {
  PathSyntax
  PortDigits
  PortRange
  TreeSyntax
  BaseSyntax
  CommandExpected
  OptionValue
  UnknownOption
}

///|
pub extend ArgumentRule with @debug.Debug::{to_repr}

///|
fn ArgumentRule::message(self : ArgumentRule) -> String {
  match self {
    PathSyntax => "path must be nonempty and contain no control characters"
    PortDigits => "port must contain decimal digits"
    PortRange => "port must be between 1 and 65535"
    TreeSyntax => "tree must be empty, next/ or v/<major>.<minor>/"
    BaseSyntax => "base must be a normalized absolute URL path ending in /"
    CommandExpected => "expected build, check or serve"
    OptionValue => "option needs a value"
    UnknownOption => "unknown option"
  }
}

///|
/// A raw argument and the rule it broke.
#derive(Debug)
pub suberror ArgumentError {
  InvalidArgument(String, ArgumentRule)
}

///|
pub extend ArgumentError with @debug.Debug::{to_repr}

///|
/// Text for CLI diagnostics.
pub fn ArgumentError::message(self : ArgumentError) -> String {
  match self {
    InvalidArgument(input, rule) =>
      "Invalid argument `\{input}`: \{rule.message()}"
  }
}

///|
/// A nonempty local path passed to the native host, which checks filesystem containment.
pub struct LocalPath {
  priv value : String
}

///|
/// Parse a local path before native I/O.
pub fn LocalPath::LocalPath(text : String) -> LocalPath raise ArgumentError {
  guard text != "" &&
    text
    .iter()
    .all(c => {
      let code = c.to_int()
      code >= 0x20 && code != 0x7f
    }) else {
    raise InvalidArgument(text, PathSyntax)
  }
  { value: text, }
}

///|
/// The path text for a host call.
pub fn LocalPath::text(self : LocalPath) -> String {
  self.value
}

///|
/// A port the loopback server can bind.
pub struct Port {
  priv value : Int32
}

///|
/// Parse decimal text in the inclusive range 1 through 65535.
pub fn Port::Port(text : String) -> Port raise ArgumentError {
  guard text != "" && text.iter().all(c => c >= '0' && c <= '9') else {
    raise InvalidArgument(text, PortDigits)
  }
  let value = @string.parse_int(text) catch {
    _ => raise InvalidArgument(text, PortRange)
  }
  guard value >= 1 && value <= 65535 else {
    raise InvalidArgument(text, PortRange)
  }
  { value, }
}

///|
/// The validated port for a host call.
pub fn Port::number(self : Port) -> Int32 {
  self.value
}

///|
/// The suffix of a root, main or released-minor site tree.
pub struct TreePrefix {
  priv value : String
}

///|
/// Whether `part` is a canonical non-negative minor-line segment (no leading zeros, max 9 digits).
fn is_canonical_segment(part : String) -> Bool {
  part.length() >= 1 &&
  part.length() <= 9 &&
  (part.length() == 1 || !part.has_prefix("0")) &&
  part.iter().all(c => c >= '0' && c <= '9')
}

///|
/// Parse the allowed root, main or released-minor tree syntax.
pub fn TreePrefix::TreePrefix(text : String) -> TreePrefix raise ArgumentError {
  if text == "" || text == "next/" {
    return { value: text, }
  }
  let parts = text.split("/").collect()
  if parts is ["v", line, ""] {
    let version = line.split(".").collect()
    if version is [major, minor] &&
      is_canonical_segment(major.to_owned()) &&
      is_canonical_segment(minor.to_owned()) {
      return { value: text, }
    }
  }
  raise InvalidArgument(text, TreeSyntax)
}

///|
/// The normalized suffix used for this tree.
pub fn TreePrefix::text(self : TreePrefix) -> String {
  self.value
}

///|
/// Validated deployment base passed by the tree-aware task.
pub struct BasePath {
  priv value : String
}

///|
/// Parse an absolute deployment URL prefix with a trailing slash.
pub fn BasePath::BasePath(text : String) -> BasePath raise ArgumentError {
  guard text.has_prefix("/") &&
    text.has_suffix("/") &&
    !text.contains("//") &&
    !text.contains("\\") &&
    !text.contains("\u{0}") &&
    !text.contains("?") &&
    !text.contains("#") &&
    !text.contains("%") &&
    !text.split("/").any(p => p == "." || p == "..") else {
    raise InvalidArgument(text, BaseSyntax)
  }
  { value: text, }
}

///|
/// The validated deployment prefix.
pub fn BasePath::text(self : BasePath) -> String {
  self.value
}

///|
/// Whether a build targets a main/release deployment (strict) or a local preview (drafts allowed).
#derive(Eq, Debug)
pub(all) enum BuildMode {
  Main
  Preview
}

///|
pub extend BuildMode with @debug.Debug::{to_repr}

///|
/// Commands describe native work after all raw CLI arguments have been parsed.
pub(all) enum Command {
  Build(
    root~ : LocalPath,
    out~ : LocalPath,
    tree~ : TreePrefix,
    mode~ : BuildMode,
  )
  Check(root~ : LocalPath, dir~ : LocalPath, base~ : BasePath?)
  Serve(root~ : LocalPath, out~ : LocalPath, port~ : Port)
}

///|
/// Parse one CLI boundary into a command with valid values.
pub fn Command::Command(args : Array[String]) -> Command raise ArgumentError {
  guard args is [command, .. rest] &&
    ["build", "check", "serve"].contains(command) else {
    raise InvalidArgument(args.join(" "), CommandExpected)
  }
  let mut root = "."
  let mut out = "_site"
  let mut tree = ""
  let mut base : String? = None
  let mut port = "4173"
  let mut mode : BuildMode = Preview
  let mut i = 0
  while i < rest.length() {
    let key = rest[i]
    match key {
      "--main" if command == "build" => {
        mode = Main
        i += 1
      }
      "--root" | "--out" | "--dir" => {
        guard i + 1 < rest.length() else {
          raise InvalidArgument(key, OptionValue)
        }
        let value = rest[i + 1]
        if key == "--root" {
          root = value
        } else {
          out = value
        }
        i += 2
      }
      "--tree-path" if command == "build" => {
        guard i + 1 < rest.length() else {
          raise InvalidArgument(key, OptionValue)
        }
        tree = rest[i + 1]
        i += 2
      }
      "--base" if command == "check" => {
        guard i + 1 < rest.length() else {
          raise InvalidArgument(key, OptionValue)
        }
        base = Some(rest[i + 1])
        i += 2
      }
      "--port" if command == "serve" => {
        guard i + 1 < rest.length() else {
          raise InvalidArgument(key, OptionValue)
        }
        port = rest[i + 1]
        i += 2
      }
      _ => raise InvalidArgument(key, UnknownOption)
    }
  }
  let root = LocalPath(root)
  let out = LocalPath(out)
  match command {
    "build" => Build(root~, out~, tree=TreePrefix(tree), mode~)
    "check" => Check(root~, dir=out, base=base.map(v => BasePath(v)))
    _ => Serve(root~, out~, port=Port(port))
  }
}
