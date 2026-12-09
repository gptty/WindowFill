#!/bin/sh
set -eu

project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
app="$project_dir/WindowFill.app"

if [ "$#" -eq 0 ]; then
    swift build --package-path "$project_dir" -c release
    bin_dir=$(swift build --package-path "$project_dir" -c release --show-bin-path)
    set -- "$bin_dir/windowfill"
fi

mkdir -p "$app/Contents/MacOS"
install -m 644 "$project_dir/App/Info.plist" "$app/Contents/Info.plist"
install -m 755 "$1" "$app/Contents/MacOS/WindowFill"
codesign --force --sign - "$app"
