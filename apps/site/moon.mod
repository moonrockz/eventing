name = "moonrockz/eventing-site"

// Tooling and site code must never publish. The pinned toolchain rejects private publication.

private = true

version = "0.3.0"

import {
  "moonrockz/telescope@0.7.0",
  "moonbitlang/async@0.22.11",
  "bobzhang/beautiful_mermaid@0.2.2",
}

description = "Static docs site generator for Eventing, excluded from publication"

repository = "https://github.com/moonrockz/eventing"

license = "Apache-2.0"

readme = "README.md"

preferred_target = "native"
