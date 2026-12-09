///|
test "local paths reject empty and control-character input" {
  assert_eq(@policy.LocalPath(".").text(), ".")
  assert_eq(@policy.LocalPath("/tmp/site").text(), "/tmp/site")
  for value in ["", "a\u{0}b", "a\nb", "a\rb", "a\u{1f}b", "a\u{7f}b"] {
    let failed = try {
      ignore(@policy.LocalPath(value))
      false
    } catch {
      @policy.InvalidArgument(_, PathSyntax) => true
      _ => false
    }
    assert_true(failed)
  }
}

///|
test "ports enforce both boundaries and decimal syntax" {
  assert_eq(@policy.Port("1").number(), 1)
  assert_eq(@policy.Port("65535").number(), 65535)
  for value in ["0", "65536", "-1", "+1", "", "x", "999999999999999999999"] {
    let failed = try {
      ignore(@policy.Port(value))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "tree prefixes are root, next or one minor line" {
  for value in ["", "next/", "v/0.3/", "v/123.456/"] {
    assert_eq(@policy.TreePrefix(value).text(), value)
  }
  for
    value in [
      "next", "latest/", "v/1/", "v/1.2.3/", "v/a.2/", "../", "v/.2/", "v/1./", "v/00.01/",
      "v/0.03/", "v/1000000000.0/",
    ] {
    let failed = try {
      ignore(@policy.TreePrefix(value))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "base paths are normalized and absolute" {
  for value in ["/", "/eventing/", "/eventing/next/"] {
    assert_eq(@policy.BasePath(value).text(), value)
  }
  for
    value in [
      "", "x/", "/x", "/x//", "/../", "/./", "/x%20/", "/x?y/", "/x#y/", "/x\\y/",
      "/x\u{0}/",
    ] {
    let failed = try {
      ignore(@policy.BasePath(value))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "command parsing returns typed values and rejects unknown or incomplete options" {
  guard @policy.Command(["build", "--tree-path", "next/", "--main"])
    is Build(root~, out~, tree~, mode~) else {
    fail("expected build")
  }
  assert_eq(root.text(), ".")
  assert_eq(out.text(), "_site")
  assert_eq(tree.text(), "next/")
  assert_eq(mode, @policy.Main)
  guard @policy.Command(["build"]) is Build(mode=preview_mode, ..) else {
    fail("expected preview build")
  }
  assert_eq(preview_mode, @policy.Preview)
  guard @policy.Command(["serve", "--port", "1"]) is Serve(port~, ..) else {
    fail("expected serve")
  }
  assert_eq(port.number(), 1)
  let trailing_unknown = try {
    ignore(@policy.Command(["check", "--main"]))
    false
  } catch {
    @policy.InvalidArgument("--main", UnknownOption) => true
    _ => false
  }
  assert_true(trailing_unknown)
  let missing_value = try {
    ignore(@policy.Command(["build", "--out"]))
    false
  } catch {
    @policy.InvalidArgument("--out", OptionValue) => true
    _ => false
  }
  assert_true(missing_value)
  for
    args in [
      [],
      ["other"],
      ["build", "--oops", "x"],
      ["check", "--main"],
      ["build", "--out"],
      ["serve", "--port", "0"],
    ] {
    let failed = try {
      ignore(@policy.Command(args))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}
