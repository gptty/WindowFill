#!/bin/sh
set -eu

if [ "$#" -gt 1 ]; then
    printf 'Usage: sh App/install.sh [applications-directory]\n' >&2
    exit 1
fi

project_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
app="$project_dir/WindowFill.app"
install_dir=${1:-/Applications}

if [ ! -d "$app" ]; then
    sh "$project_dir/App/package.sh"
fi
codesign --verify --strict "$app"

mkdir -p "$install_dir"
install_dir=$(CDPATH= cd -- "$install_dir" && pwd)
installed="$install_dir/WindowFill.app"

if [ -e "$installed" ] || [ -L "$installed" ]; then
    if ! cmp -s "$app/Contents/Info.plist" "$installed/Contents/Info.plist" ||
       ! cmp -s "$app/Contents/MacOS/WindowFill" "$installed/Contents/MacOS/WindowFill"; then
        printf 'A different build is already at %s. Quit WindowFill and replace the app in Finder to update.\n' "$installed" >&2
        exit 1
    fi
else
    if [ ! -w "$install_dir" ]; then
        printf 'Cannot write to %s. Try sh App/install.sh "$HOME/Applications".\n' "$install_dir" >&2
        exit 1
    fi

    staging=$(mktemp -d "$install_dir/.windowfill-install.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    ditto "$app" "$staging/WindowFill.app"
    codesign --verify --strict "$staging/WindowFill.app"
    mv "$staging/WindowFill.app" "$installed"
fi

codesign --verify --strict "$installed"
open -a "$installed" --args --enable-login
printf 'WindowFill opened from %s.\n' "$installed"
printf 'Use its menu bar icon to grant Accessibility access and check Launch at Login.\n'
