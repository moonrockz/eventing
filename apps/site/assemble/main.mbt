///|
/// Usage errors reported when parsing CLI arguments for `assemble`.
suberror AssembleUsageError {
  OptionValue(String)
  UnknownOption(String)
  InvalidPath(@policy.ArgumentError)
}

///|
fn AssembleUsageError::message(self : AssembleUsageError) -> String {
  match self {
    OptionValue(key) => "Invalid argument `\{key}`: option needs a value"
    UnknownOption(key) => "Invalid argument `\{key}`: unknown option"
    InvalidPath(error) => error.message()
  }
}

///|
/// Validated CLI options for the versioned site assembler.
struct AssembleOptions {
  root : @policy.LocalPath
  site : @policy.LocalPath
  releases : @policy.LocalPath?
}

///|
/// Parse CLI arguments (excluding argv[0]) into validated local paths.
fn parse_assemble_options(
  args : Array[String],
) -> AssembleOptions raise AssembleUsageError {
  let mut root = "../.."
  let mut site : String? = None
  let mut releases : String? = None
  let mut i = 0
  while i < args.length() {
    let key = args[i]
    match key {
      "--root" | "--site" | "--releases" => {
        guard i + 1 < args.length() else { raise OptionValue(key) }
        let value = args[i + 1]
        match key {
          "--root" => root = value
          "--site" => site = Some(value)
          _ => releases = Some(value)
        }
        i += 2
      }
      _ => raise UnknownOption(key)
    }
  }
  let root = @policy.LocalPath(root) catch { error => raise InvalidPath(error) }
  let site = @policy.LocalPath(site.unwrap_or("\{root.text()}/_site")) catch {
    error => raise InvalidPath(error)
  }
  let releases = match releases {
    Some(path) =>
      Some(@policy.LocalPath(path) catch { error => raise InvalidPath(error) })
    None => None
  }
  { root, site, releases, }
}

///|
/// Read every release of the repository with `gh api --paginate`, one release on each line.
/// `gh` finds the repository from the git remote or `GH_REPO`, and uses `GH_TOKEN`.
async fn read_releases(root : String) -> String {
  let (code, stdout, stderr) = @process.collect_output(
    "gh",
    [
      "api", "--paginate", "repos/{owner}/{repo}/releases", "--jq", releases_filter,
    ],
    cwd=root,
  ) catch {
    error =>
      raise @model.Invalid([@model.problem("gh api", "does not run: \{error}")])
  }
  if code != 0 {
    let detail = stderr.text() catch { _ => "" }
    raise @model.Invalid([
      @model.problem("gh api", "cannot read the releases: \{detail}"),
    ])
  }
  stdout.text() catch {
    _ => ""
  }
}

///|
/// Unpack the site asset `archive` of `release` into `to`. A file that does not unpack fails with the
/// release tag.
async fn unpack(release : String, archive : String, to : String) -> Unit {
  @fs.mkdir(to, recursive=true, allow_exist=true)
  let (code, _, stderr) = @process.collect_output("tar", [
    "-xzf", archive, "-C", to,
  ]) catch {
    error =>
      raise @model.Invalid([
        @model.problem(release, "tar does not run: \{error}"),
      ])
  }
  if code != 0 {
    let detail = stderr.text() catch { _ => "" }
    raise @model.Invalid([
      @model.problem(
        release,
        "the site asset does not unpack: \{detail.trim()}",
      ),
    ])
  }
  if !@fs.exists("\{to}/index.html") {
    raise @model.Invalid([
      @model.problem(release, "the site asset has no `index.html`"),
    ])
  }
}

///|
/// Download the site asset of `release` into `dir` with `gh release download`.
async fn download(root : String, release : Release, dir : String) -> String {
  let name = release.version.minor_line().asset_name()
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  let (code, _, stderr) = @process.collect_output(
    "gh",
    [
      "release",
      "download",
      release.tag,
      "--pattern",
      name,
      "--dir",
      dir,
      "--clobber",
    ],
    cwd=root,
  ) catch {
    error =>
      raise @model.Invalid([
        @model.problem(release.tag, "gh does not run: \{error}"),
      ])
  }
  if code != 0 {
    let detail = stderr.text() catch { _ => "" }
    raise @model.Invalid([
      @model.problem(release.tag, "cannot download `\{name}`: \{detail.trim()}"),
    ])
  }
  "\{dir}/\{name}"
}

///|
/// Usage: `assemble [--root <dir>] [--site <dir>] [--releases <file>]`. The root is the repository,
/// `../..` by default, and the site is `<root>/_site`, where the build wrote the `next` tree to
/// `next/`. The releases come from `gh api --paginate`, or from `--releases`, a file in the same
/// format. The site assets are downloaded below `<root>/_build/site-assets/`.
async fn main {
  let options = parse_assemble_options(@env.args()[1:].to_owned()) catch {
    error => {
      eprintln("error: \{error.message()}")
      eprintln(
        "Usage: assemble [--root <dir>] [--site <dir>] [--releases <file>]",
      )
      @env.exit(2)
      return
    }
  }
  let selected = run(options) catch {
    @model.Invalid(problems) => {
      for p in problems {
        eprintln("error: \{p.render()}")
      }
      eprintln("assemble: \{problems.length()} problem(s)")
      @env.exit(1)
      []
    }
    error => {
      eprintln("error: \{error}")
      @env.exit(1)
      []
    }
  }
  if selected.is_empty() {
    println(
      "assemble: no release at or above `versions.since`; the root shows `main` with the pre-release banner",
    )
  } else {
    println(
      "assemble: the latest version is \{selected[0].version.minor_line().text()}",
    )
  }
}

///|
/// Assemble the site for `options` and return the selected releases.
async fn run(options : AssembleOptions) -> Array[Release] {
  let root = options.root.text()
  let site = options.site.text()
  let assets_dir = "\{root}/_build/site-assets"
  let site_json = @fs.read_file("\{root}/site/site.json").text()
  let config = @model.SiteConfig::parse("site/site.json", site_json)
  let since = versions_since(site_json)
  if !@fs.exists("\{site}/next/index.html") {
    raise @model.Invalid([
      @model.problem(
        site, "has no `next` tree; run `mise run build:site -- --main --tree next`",
      ),
    ])
  }
  let text = match options.releases {
    None => read_releases(root)
    Some(releases_file) => @fs.read_file(releases_file.text()).text()
  }
  let selected = select_releases(parse_releases(text), since)
  let missing = missing_assets(selected)
  if !missing.is_empty() {
    raise @model.Invalid(missing)
  }
  for release in selected {
    let line = release.version.minor_line()
    let archive = download(root, release, "\{assets_dir}/\{line.text()}")
    let tree = "\{site}/v/\{line.text()}"
    if @fs.exists(tree) {
      @fs.rmdir(tree, recursive=true)
    }
    unpack(release.tag, archive, tree)
    println("assemble: \{release.tag} gives /\{line.tree_path()}")
  }
  assemble_site(site, {
    base: config.base_path,
    site_url: config.site_url,
    lines: selected.map(release => release.version.minor_line()),
  })
  selected
}
