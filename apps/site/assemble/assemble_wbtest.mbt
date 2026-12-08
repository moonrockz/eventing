///|
/// One line of `gh api --paginate` output with `releases_filter`.
fn release_line(
  tag : String,
  assets~ : String = "",
  draft~ : Bool = false,
  prerelease~ : Bool = false,
) -> String {
  "\{tag}\t\{draft}\t\{prerelease}\t\{assets}"
}

///|
fn tags(releases : Array[Release]) -> Array[String] {
  releases.map(release => release.tag)
}

///|
test "ReleaseVersion and MinorLine enforce bounds and reject overflow or leading zeros" {
  let min_v = ReleaseVersion::from_tag("v0.0.0")
  assert_eq(min_v.minor_line().text(), "0.0")
  let max_v = ReleaseVersion::from_tag("v999999999.999999999.999999999")
  assert_eq(max_v.minor_line().text(), "999999999.999999999")
  assert_true(min_v < max_v)
  for
    bad in [
      "0.3.0", "v0.3", "v0.3.0.1", "v0.3.", "v0.03.0", "v01.0.0", "v0.3.00", "v0.3.4294967296",
      "v1000000000.0.0", "v0.3.-1", "tools-v0.3.0",
    ] {
    let rejected = try {
      ignore(ReleaseVersion::from_tag(bad))
      false
    } catch {
      InvalidVersion(_, _) => true
    }
    assert_true(rejected, msg=bad)
  }
  assert_eq(MinorLine("0.3").asset_name(), "site-0.3.tar.gz")
  assert_eq(MinorLine("0.3").tree_path(), "v/0.3/")
  for
    bad in ["", "0", "0.3.0", "01.3", "0.03", "0.1000000000", "a.3", "0.", ".3"] {
    let rejected = try {
      ignore(MinorLine(bad))
      false
    } catch {
      InvalidVersion(_, _) => true
    }
    assert_true(rejected, msg=bad)
  }
}

///|
test "overflowing release tags are ignored during release selection" {
  let text = [
    release_line("v0.3.4294967296", assets="site-0.3.tar.gz"),
    release_line("v0.3.2", assets="site-0.3.tar.gz"),
  ].join("\n")
  assert_eq(tags(select_releases(parse_releases(text), MinorLine("0.3"))), [
    "v0.3.2",
  ])
}

///|
test "Patch release" {
  let text = [
    release_line("v0.3.3", assets="site-0.3.tar.gz"),
    release_line("v0.3.2", assets="site-0.3.tar.gz"),
  ].join("\n")
  assert_eq(tags(select_releases(parse_releases(text), MinorLine("0.3"))), [
    "v0.3.3",
  ])
}

///|
test "Release before site assets" {
  let text = [
    release_line("v0.2.0"),
    release_line("v0.1.0"),
    release_line("tools-v0.1.3"),
  ].join("\n")
  assert_eq(select_releases(parse_releases(text), MinorLine("0.3")), [])
}

///|
test "More than 30 releases" {
  let lines = []
  for patch = 38; patch >= 0; patch = patch - 1 {
    lines.push(release_line("v0.5.\{patch}", assets="site-0.5.tar.gz"))
  }
  for patch = 5; patch >= 0; patch = patch - 1 {
    lines.push(release_line("v0.3.\{patch}", assets="site-0.3.tar.gz"))
  }
  assert_eq(lines.length(), 45)
  let selected = select_releases(
    parse_releases(lines.join("\n")),
    MinorLine("0.3"),
  )
  assert_eq(tags(selected), ["v0.5.38", "v0.3.5"])
}

///|
test "drafts, prereleases, tools tags and other tags are left out" {
  let text = [
    release_line("v0.4.0", draft=true),
    release_line("v0.4.0-rc.1", prerelease=true),
    release_line("v0.3.1", prerelease=true),
    release_line("tools-v0.3.0", assets="site-0.3.tar.gz"),
    release_line("v0.3.0", assets="checksums.txt,site-0.3.tar.gz"),
    release_line("nightly"),
  ].join("\n")
  let selected = select_releases(parse_releases(text), MinorLine("0.3"))
  assert_eq(tags(selected), ["v0.3.0"])
  assert_eq(selected[0].assets, ["checksums.txt", "site-0.3.tar.gz"])
  assert_eq(missing_assets(selected), [])
}

///|
test "Missing asset" {
  let text = [
    release_line("v0.4.0"),
    release_line("v0.3.0", assets="site-0.3.tar.gz"),
  ].join("\n")
  let selected = select_releases(parse_releases(text), MinorLine("0.3"))
  assert_eq(missing_assets(selected).map(p => p.render()), [
    "v0.4.0: the release has no site asset `site-0.4.tar.gz`",
  ])
}

///|
test "versions.since comes from site.json" {
  assert_eq(
    versions_since("{\"versions\": {\"since\": \"0.3\"}}"),
    MinorLine("0.3"),
  )
  for
    bad in [
      "{}", "{\"versions\": {\"since\": \"0.03\"}}", "{\"versions\": {\"since\": \"0.4294967296\"}}",
    ] {
    let message = try versions_since(bad) catch {
      @model.Invalid(problems) => problems[0].render()
    } noraise {
      _ => ""
    }
    assert_eq(
      message, "site/site.json: `versions.since` must be a minor line, such as \"0.3\"",
    )
  }
}

///|
test "assemble options parse typed local paths and reject unknown or incomplete flags" {
  let defaults = parse_assemble_options([])
  assert_eq(defaults.root.text(), "../..")
  assert_eq(defaults.site.text(), "../../_site")
  assert_true(defaults.releases is None)
  let custom = parse_assemble_options([
    "--root", ".", "--site", "_site", "--releases", "releases.tsv",
  ])
  assert_eq(custom.root.text(), ".")
  assert_eq(custom.site.text(), "_site")
  assert_eq(custom.releases.map(p => p.text()), Some("releases.tsv"))
  let unknown = try {
    ignore(parse_assemble_options(["--rooot", "."]))
    false
  } catch {
    UnknownOption("--rooot") => true
    _ => false
  }
  assert_true(unknown)
  let incomplete = try {
    ignore(parse_assemble_options(["--releases"]))
    false
  } catch {
    OptionValue("--releases") => true
    _ => false
  }
  assert_true(incomplete)
  let bad_path = try {
    ignore(parse_assemble_options(["--site", "bad\npath"]))
    false
  } catch {
    InvalidPath(@policy.InvalidArgument(_, PathSyntax)) => true
    _ => false
  }
  assert_true(bad_path)
}

///|
async fn test_dir(name : String) -> String {
  @fs.tmpdir(prefix="ev-assemble-\{name}")
}

///|
async test "fixture archive unpacks, and a corrupt one names the release" {
  let dir = test_dir("archive")
  defer @fs.rmdir(dir, recursive=true)
  write_text("\{dir}/tree/index.html", "<p>0.3</p>")
  let (code, _, _) = @process.collect_output("tar", [
    "-czf",
    "\{dir}/site-0.3.tar.gz",
    "-C",
    "\{dir}/tree",
    ".",
  ])
  assert_eq(code, 0)
  unpack("v0.3.0", "\{dir}/site-0.3.tar.gz", "\{dir}/out")
  assert_eq(@fs.read_file("\{dir}/out/index.html").text(), "<p>0.3</p>")
  write_text("\{dir}/bad.tar.gz", "not an archive")
  let message = try unpack("v0.3.1", "\{dir}/bad.tar.gz", "\{dir}/bad") catch {
    @model.Invalid(problems) => problems[0].file
    _ => "another error"
  } noraise {
    _ => "no error"
  }
  assert_eq(message, "v0.3.1")
}

///|
fn tree_page(base : String, link : String) -> String {
  "<!DOCTYPE html><html data-base=\"\{base}\" data-site-root=\"/eventing/\"><head><title>T</title><link href=\"\{base}assets/site.css\" rel=\"stylesheet\"></head><body><div class=\"version-banner\"></div><a href=\"\{base}\{link}\">x</a></body></html>"
}

///|
async fn write_tree(
  dir : String,
  path : String,
  routes : Array[String],
) -> Unit {
  let base = "/eventing/\{path}"
  for route in routes {
    write_text("\{dir}/\{path}\{route}index.html", tree_page(base, route))
  }
  write_text("\{dir}/\{path}assets/site.css", "a{}")
  write_text("\{dir}/\{path}search-index.json", "[{\"route\":\"/docs/\"}]")
}

///|
async test "No release" {
  let dir = test_dir("no-release")
  defer @fs.rmdir(dir, recursive=true)
  write_tree(dir, "next/", ["", "docs/"])
  assemble_site(dir, {
    base: "/eventing/",
    site_url: "https://example.test/eventing/",
    lines: [],
  })
  let root = @fs.read_file("\{dir}/index.html").text()
  assert_true(root.contains("data-base=\"/eventing/\""))
  assert_true(root.contains("href=\"/eventing/assets/site.css\""))
  assert_true(
    root.contains(
      "<div class=\"version-banner\"><p>Pre-release docs. No versioned site release is published yet. These pages show <code>main</code>.</p></div>",
    ),
  )
  assert_false(root.contains("rel=\"canonical\""))
  let next = @fs.read_file("\{dir}/next/docs/index.html").text()
  assert_true(next.contains("Pre-release docs."))
  assert_true(next.contains("href=\"/eventing/next/docs/\""))
  assert_false(@fs.exists("\{dir}/latest"))
  assert_eq(
    @fs.read_file("\{dir}/versions.json").text(),
    "{ \"latest\": null, \"next\": true, \"versions\": [] }\n",
  )
}

///|
async test "Old version page and Page in latest" {
  let dir = test_dir("two-trees")
  defer @fs.rmdir(dir, recursive=true)
  write_tree(dir, "next/", ["", "docs/design/overview/"])
  write_tree(dir, "v/0.4/", ["", "docs/design/overview/"])
  write_tree(dir, "v/0.3/", ["", "docs/design/overview/", "docs/old/"])
  assemble_site(dir, {
    base: "/eventing/",
    site_url: "https://example.test/eventing/",
    lines: [MinorLine("0.4"), MinorLine("0.3")],
  })
  let old = @fs.read_file("\{dir}/v/0.3/docs/design/overview/index.html").text()
  assert_true(
    old.contains(
      "<p>You are reading 0.3 docs. The latest is 0.4. <a href=\"/eventing/latest/docs/design/overview/\">Open the latest docs</a>.</p>",
    ),
  )
  assert_true(
    old.contains(
      "<link rel=\"canonical\" href=\"https://example.test/eventing/latest/docs/design/overview/\"></head>",
    ),
  )
  let gone = @fs.read_file("\{dir}/v/0.3/docs/old/index.html").text()
  assert_true(
    gone.contains("<a href=\"/eventing/latest/\">Open the latest docs</a>"),
  )
  assert_false(gone.contains("rel=\"canonical\""))
  let newest = @fs.read_file("\{dir}/v/0.4/index.html").text()
  assert_true(newest.contains("<div class=\"version-banner\"></div>"))
  assert_true(newest.contains("href=\"https://example.test/eventing/latest/\""))
  let latest = @fs.read_file("\{dir}/latest/docs/design/overview/index.html").text()
  assert_true(latest.contains("data-base=\"/eventing/latest/\""))
  assert_true(
    latest.contains("href=\"/eventing/latest/docs/design/overview/\""),
  )
  assert_false(latest.contains("rel=\"canonical\""))
  let root = @fs.read_file("\{dir}/docs/design/overview/index.html").text()
  assert_true(root.contains("data-base=\"/eventing/\""))
  assert_true(root.contains("<div class=\"version-banner\"></div>"))
  assert_true(
    root.contains(
      "<link rel=\"canonical\" href=\"https://example.test/eventing/latest/docs/design/overview/\">",
    ),
  )
  let next = @fs.read_file("\{dir}/next/index.html").text()
  assert_true(
    next.contains(
      "<p>You are reading docs for <code>main</code>, which is not released. The latest is 0.4.</p>",
    ),
  )
  assert_eq(
    @fs.read_file("\{dir}/versions.json").text(),
    "{ \"latest\": \"0.4\", \"next\": true, \"versions\": [\"0.4\", \"0.3\"] }\n",
  )
}
