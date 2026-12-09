#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/windowfill-tests.XXXXXX")
trap 'rm -f "$test_dir/geometry-tests"; rmdir "$test_dir"' EXIT

swiftc "$root/Sources/WindowFill/Geometry.swift" "$root/Tests/GeometryTests.swift" -o "$test_dir/geometry-tests"
"$test_dir/geometry-tests"
