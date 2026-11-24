# Request format adapted from idb

`idb.proto` is a trimmed copy of [idb](https://github.com/facebook/idb)'s `idb.proto` at
c793afad2a31092628f7013cf1aa96f266c85024 (v1.7.8), under its MIT licence, which is in `THIRD_PARTY_NOTICES` at the
root of this repository. Upstream path: `proto/idb.proto`. The files in `Generated/` come from it and are never
edited by hand.

## What was trimmed

Whole calls and whole messages only; every kept line is as upstream (package, service name, field numbers, enum
values, Meta's header). Kept calls: `describe`, `accessibility_info`, `get_orientation`, `set_orientation`,
`hinge_angle`, `hid`, `list_apps`, and every message they reach (23 of upstream's 138 messages and enums).

## Regenerating

Users and CI never run the generator; the output is committed. It needs `protoc` (protobuf's release zip) and the two
plugins built from the checkouts SwiftPM resolved, so the generated code matches the runtime packages:

```sh
swift package resolve
swift build -c release --product protoc-gen-swift --package-path .build/checkouts/swift-protobuf --scratch-path <dir>/pb
swift build -c release --product protoc-gen-grpc-swift-2 --package-path .build/checkouts/grpc-swift-protobuf --scratch-path <dir>/gp
PATH=<protoc dir>/bin:<dir>/pb/release:<dir>/gp/release:$PATH scripts/generate-idb.sh
```

Generated with protoc 36.2, protoc-gen-swift 1.41.0, and protoc-gen-grpc-swift-2 2.5.0.

To find upstream changes worth taking, list idb's commits to `proto/idb.proto` since the recorded one (in an idb
checkout: `log --oneline c793afad..main -- proto/idb.proto`).
