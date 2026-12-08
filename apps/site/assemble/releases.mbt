///|
/// The syntax rule that a release tag or minor-line string broke.
#derive(Eq, Debug)
enum VersionRule {
  TagPrefix
  PartCount
  EmptyPart
  PartLength
  LeadingZero
  NonDigit
}

///|
/// A raw version or minor-line string and the rule it broke.
#derive(Eq, Debug)
suberror VersionError {
  InvalidVersion(String, VersionRule)
}

///|
/// Parse one bounded decimal version component: 1 to 9 ASCII digits with no
/// leading zero on multi-digit components. This prevents Int32 overflow.
fn parse_component(
  input : String,
  part : StringView,
) -> Int32 raise VersionError {
  guard !part.is_empty() else { raise InvalidVersion(input, EmptyPart) }
  guard part.length() <= 9 else { raise InvalidVersion(input, PartLength) }
  guard !(part.length() > 1 && part.has_prefix("0")) else {
    raise InvalidVersion(input, LeadingZero)
  }
  let mut value = 0
  for c in part {
    guard c >= '0' && c <= '9' else { raise InvalidVersion(input, NonDigit) }
    value = value * 10 + (c.to_int() - '0'.to_int())
  }
  value
}

///|
/// A validated `major.minor` release line with bounded non-negative components.
#derive(Eq, Compare, Hash, Debug)
struct MinorLine {
  major : Int32
  minor : Int32
}

///|
/// Parse a `major.minor` line such as `"0.3"`.
fn MinorLine::MinorLine(text : String) -> MinorLine raise VersionError {
  let parts = text.split(".").collect()
  guard parts is [major_text, minor_text] else {
    raise InvalidVersion(text, PartCount)
  }
  let major = parse_component(text, major_text)
  let minor = parse_component(text, minor_text)
  { major, minor, }
}

///|
/// The formatted `major.minor` text, such as `"0.3"`.
fn MinorLine::text(self : MinorLine) -> String {
  "\{self.major}.\{self.minor}"
}

///|
/// The tree path below `_site/`, such as `"v/0.3/"`.
fn MinorLine::tree_path(self : MinorLine) -> String {
  "v/\{self.text()}/"
}

///|
/// The site archive filename for this minor line, such as `"site-0.3.tar.gz"`.
fn MinorLine::asset_name(self : MinorLine) -> String {
  "site-\{self.text()}.tar.gz"
}

///|
/// A validated `major.minor.patch` release version with bounded non-negative
/// components.
#derive(Eq, Compare, Debug)
struct ReleaseVersion {
  major : Int32
  minor : Int32
  patch : Int32
}

///|
/// Parse a GitHub release tag of the form `v<major>.<minor>.<patch>`.
/// Other tags (such as `tools-v0.1.3` or `nightly`) are rejected.
fn ReleaseVersion::from_tag(tag : String) -> ReleaseVersion raise VersionError {
  guard tag.has_prefix("v") else { raise InvalidVersion(tag, TagPrefix) }
  let parts = tag[1:].split(".").collect()
  guard parts is [major_text, minor_text, patch_text] else {
    raise InvalidVersion(tag, PartCount)
  }
  let major = parse_component(tag, major_text)
  let minor = parse_component(tag, minor_text)
  let patch = parse_component(tag, patch_text)
  { major, minor, patch, }
}

///|
/// The `MinorLine` derived from this valid `ReleaseVersion`.
fn ReleaseVersion::minor_line(self : ReleaseVersion) -> MinorLine {
  { major: self.major, minor: self.minor, }
}

///|
/// One GitHub release, as the deploy reads it: the tag, its parsed version,
/// draft/prerelease flags and asset names.
#derive(Eq, Debug)
struct Release {
  tag : String
  version : ReleaseVersion
  draft : Bool
  prerelease : Bool
  assets : Array[String]
}

///|
/// The `jq` filter that `gh api --paginate` applies to each page of releases. It writes one release
/// on each line: the tag, the draft and prerelease flags, and the asset names joined with `,`, with
/// tabs between the fields. Each page gives its own lines, so no page limit drops a release.
let releases_filter : String = ".[] | [.tag_name, .draft, .prerelease, ([.assets[].name] | join(\",\"))] | @tsv"

///|
/// The releases in the output of `gh api --paginate` with `releases_filter`. A line whose tag is not
/// a bounded `vX.Y.Z` version is left out, because it names no workspace minor line.
fn parse_releases(text : String) -> Array[Release] {
  let found = []
  for line in text.split("\n") {
    let fields = line.split("\t").map(field => field.to_owned()).collect()
    guard fields.length() == 4 else { continue }
    let version = ReleaseVersion::from_tag(fields[0]) catch { _ => continue }
    found.push({
      tag: fields[0],
      version,
      draft: fields[1] == "true",
      prerelease: fields[2] == "true",
      assets: fields[3]
      .split(",")
      .map(name => name.to_owned())
      .filter(name => name != "")
      .collect(),
    })
  }
  found
}

///|
/// The release that the deploy uses for each minor line, newest line first: the newest release of the
/// line by semantic version. Drafts, prereleases and lines below `since` are left out.
fn select_releases(
  releases : Array[Release],
  since : MinorLine,
) -> Array[Release] {
  let newest : Map[MinorLine, Release] = Map([])
  for release in releases {
    let line = release.version.minor_line()
    if release.draft || release.prerelease || line < since {
      continue
    }
    match newest.get(line) {
      Some(kept) if kept.version >= release.version => ()
      _ => newest.set(line, release)
    }
  }
  let selected = newest.values().collect()
  selected.sort_by((a, b) => Compare::compare(b.version, a.version))
  selected
}

///|
/// A problem for each selected release that has no site asset. The problem names the release tag.
fn missing_assets(selected : Array[Release]) -> Array[@model.Problem] {
  selected.filter_map(release => {
    let name = release.version.minor_line().asset_name()
    if release.assets.contains(name) {
      None
    } else {
      Some(
        @model.problem(release.tag, "the release has no site asset `\{name}`"),
      )
    }
  })
}

///|
/// The `versions.since` value of the text of `site/site.json`: the first minor line that ships site
/// assets.
fn versions_since(text : String) -> MinorLine raise @model.Invalid {
  let json = @json.parse(text) catch {
    error =>
      raise @model.Invalid([
        @model.problem("site/site.json", "not valid JSON: \{error}"),
      ])
  }
  guard json is Object(fields) &&
    fields.get("versions") is Some(Object(versions)) &&
    versions.get("since") is Some(String(since_text)) else {
    raise @model.Invalid([
      @model.problem(
        "site/site.json", "`versions.since` must be a minor line, such as \"0.3\"",
      ),
    ])
  }
  MinorLine(since_text) catch {
    _ =>
      raise @model.Invalid([
        @model.problem(
          "site/site.json", "`versions.since` must be a minor line, such as \"0.3\"",
        ),
      ])
  }
}
