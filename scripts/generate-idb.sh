#!/bin/bash
# Regenerate Sources/XcdevKit/Idb/Generated/ from Sources/XcdevKit/Idb/idb.proto.
# Run from anywhere; paths are relative to the repository root. Users and CI never run this: the output is committed.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
proto_dir="$root/Sources/XcdevKit/Idb"
out_dir="$proto_dir/Generated"

missing=0
need() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "error: $1 is not on PATH." >&2
        echo "  $2" >&2
        missing=1
    fi
}
need protoc "Download protoc-<version>-osx-aarch_64.zip from the protobuf release page and put its bin/ on PATH."
need protoc-gen-swift "Run: swift build -c release --product protoc-gen-swift --package-path .build/checkouts/swift-protobuf --scratch-path <dir>, then put <dir>/release on PATH."
need protoc-gen-grpc-swift-2 "Run: swift build -c release --product protoc-gen-grpc-swift-2 --package-path .build/checkouts/grpc-swift-protobuf --scratch-path <dir>, then put <dir>/release on PATH."
if [ "$missing" -ne 0 ]; then
    echo "Build the two plugins from the checkouts SwiftPM resolved (swift package resolve first), so the generated code matches the runtime packages." >&2
    exit 1
fi

mkdir -p "$out_dir"
protoc \
    --proto_path="$proto_dir" \
    --swift_out="$out_dir" \
    --swift_opt=Visibility=Internal \
    --grpc-swift-2_out="$out_dir" \
    --grpc-swift-2_opt=Visibility=Internal,Server=false,Client=true \
    "$proto_dir/idb.proto"

echo "Generated into ${out_dir#"$root"/}"
