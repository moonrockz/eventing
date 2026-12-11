Feature: One version across the workspace
  All modules share one version. The check lists each place that has another version. The set command
  changes the version of each module, the imports between modules and the version strings in the sources.

  Scenario: Read the version
    Given the text:
      """
      name = "moonrockz/eventing"

      version = "0.1.0"
      """
    Then the module version is "0.1.0"

  Scenario: A file with no version line has no version
    Given the text:
      """
      name = "moonrockz/eventing"
      """
    Then there is no module version

  Scenario: Set the version keeps everything else
    Given the text:
      """
      # A comment

      name = "moonrockz/eventing"

      version = "0.1.0"

      description = "Eventing"
      """
    When I set the module version to "0.0.1"
    Then the result is:
      """
      # A comment

      name = "moonrockz/eventing"

      version = "0.0.1"

      description = "Eventing"
      """

  Scenario: Only sibling imports change
    Given the text:
      """
      import {
        "moonrockz/eventing@0.1.0",
        "moonrockz/expect@0.8.0",
        "moonrockz/moonspec@0.13.0",
      }
      """
    When I set the imports of "moonrockz/eventing,moonrockz/eventing-sqlite" to "0.0.1"
    Then the result is:
      """
      import {
        "moonrockz/eventing@0.0.1",
        "moonrockz/expect@0.8.0",
        "moonrockz/moonspec@0.13.0",
      }
      """

  Scenario: Mismatches are listed
    Given a file "pkgs/eventing/moon.mod" with the text:
      """
      name = "moonrockz/eventing"

      version = "0.1.0"
      """
    When I look for versions other than "0.0.1"
    Then the mismatches are "pkgs/eventing/moon.mod: found 0.1.0, expected 0.0.1"

  Scenario: A sibling import and a third-party import in a module
    Given a file "a/moon.mod" with the text:
      """
      name = "moonrockz/a"

      version = "0.0.1"
      """
    And a file "b/moon.mod" with the text:
      """
      name = "moonrockz/b"

      version = "0.0.1"

      import {
        "moonrockz/a@0.1.0",
        "moonrockz/expect@0.8.0",
      }
      """
    When I look for versions other than "0.0.1"
    Then the mismatches are "b/moon.mod: found 0.1.0, expected 0.0.1"

  Scenario: A version string in a source file
    Given a file "pkgs/eventing/lib_test.mbt" with the text:
      """
      inspect(@eventing.version(), content="0.1.0")
      """
    When I look for versions other than "0.0.1"
    Then the mismatches are "pkgs/eventing/lib_test.mbt: found 0.1.0, expected 0.0.1"

  Scenario: An unrelated version-like string in a version file is left alone
    Given a file "pkgs/eventing/lib.mbt" with the text:
      """
      pub let spec : String = "1.0.0"

      pub fn version() -> String {
        "0.1.0"
      }
      """
    When I look for versions other than "0.1.0"
    Then the mismatches are ""
    When I look for versions other than "0.0.1"
    Then the mismatches are "pkgs/eventing/lib.mbt: found 0.1.0, expected 0.0.1"

  Scenario: Set changes only the version of a version file
    Given a file "pkgs/eventing/lib.mbt" with the text:
      """
      pub let spec : String = "1.0.0"

      pub fn version() -> String {
        "0.1.0"
      }
      """
    When I set the versions of the files to "0.0.1"
    Then the result is:
      """
      pub let spec : String = "1.0.0"

      pub fn version() -> String {
        "0.0.1"
      }
      """

  Scenario: An npm adapter package.json checks version and peerDependencies but ignores workspace devDependencies
    Given a file "sdks/ts/packages/eventing-sqlite/package.json" with the text:
      """
      {
        "name": "@moonrockz/eventing-sqlite",
        "version": "0.4.0",
        "peerDependencies": {
          "@moonrockz/eventing": "0.3.0",
          "@sqlite.org/sqlite-wasm": "3.54.1-build1"
        },
        "devDependencies": {
          "@moonrockz/eventing": "workspace:*"
        }
      }
      """
    When I look for versions other than "0.4.0"
    Then the mismatches are "sdks/ts/packages/eventing-sqlite/package.json: found 0.3.0, expected 0.4.0"

  Scenario: Set updates package.json version and peerDependencies without touching workspace devDependencies
    Given a file "sdks/ts/packages/eventing-jsonl/package.json" with the text:
      """
      {
        "name": "@moonrockz/eventing-jsonl",
        "version": "0.4.0",
        "peerDependencies": {
          "@moonrockz/eventing": "0.4.0"
        },
        "devDependencies": {
          "@moonrockz/eventing": "workspace:*"
        }
      }
      """
    When I set the versions of the files to "0.5.0"
    Then the result is:
      """
      {
        "name": "@moonrockz/eventing-jsonl",
        "version": "0.5.0",
        "peerDependencies": {
          "@moonrockz/eventing": "0.5.0"
        },
        "devDependencies": {
          "@moonrockz/eventing": "workspace:*"
        }
      }
      """

  Scenario: Scala version.sbt mismatch is detected
    Given a file "sdks/scala/version.sbt" with the text:
      """
      ThisBuild / version := "0.4.0"
      """
    When I look for versions other than "0.5.0"
    Then the mismatches are "sdks/scala/version.sbt: found 0.4.0, expected 0.5.0"

  Scenario: Set updates Scala version.sbt
    Given a file "sdks/scala/version.sbt" with the text:
      """
      ThisBuild / version := "0.4.0"
      """
    When I set the versions of the files to "0.5.0"
    Then the result is:
      """
      ThisBuild / version := "0.5.0"
      """
