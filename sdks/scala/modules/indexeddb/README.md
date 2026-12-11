# `eventing-indexeddb` (Scala.js)

Scala.js (`JSPlatform` only) IndexedDB adapter for `io.github.moonrockz.eventing`, backed by `@moonrockz/eventing-indexeddb/bridge` with zero Node.js runtime imports.

## Setup

1. Add the Scala.js dependency and configure **ESModule** linking in `build.sbt`:

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-indexeddb" % "0.5.0"
scalaJSLinkerConfig ~= (_.withModuleKind(org.scalajs.linker.interface.ModuleKind.ESModule))
```

2. Install the matching npm bridge package (same lockstep version):

```bash
npm install @moonrockz/eventing-indexeddb@0.5.0
```

For Node.js tests without a browser, also install `fake-indexeddb` as a dev dependency.
