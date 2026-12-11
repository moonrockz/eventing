name = "moonrockz/eventing-native-bridge"

private = true

version = "0.5.0"

preferred_target = "native"

import {
  "moonrockz/eventing@0.5.0",
  "moonrockz/eventing-jsonl@0.5.0",
  "moonrockz/eventing-sqlite@0.5.0",
  "moonrockz/eventing-postgres@0.5.0",
  "moonrockz/eventing-js-bridge@0.5.0",
  "moonbitstack/moondb@0.3.3",
  "moonbitlang/async@0.22.11",
}

description = "Private native C-ABI foreign_library bridge for moonrockz/eventing JVM and Scala Native hosts"

license = "Apache-2.0"
