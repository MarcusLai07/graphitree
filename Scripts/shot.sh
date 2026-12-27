#!/bin/bash
# Renders a Graphitree panel, or the whole main window, to a PNG without showing a window or taking focus.
# Every picture is drawn from a made-up home folder, so none can show your real projects or settings.
# It's made the first time (see Tests/MadeUpFolder.swift), in $MADE_UP_HOME or the temporary folder.
# Usage: Scripts/shot.sh <panel> <out.png> [-key value …]     (the panels are listed in Shots/main.swift)
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cd "$(dirname "$0")/.."
home="${MADE_UP_HOME:-${TMPDIR:-/tmp}/graphitree-made-up}"
[ -e "$home" ] || Scripts/test.sh --made-up "$home" >&2
home="$(cd "$home" && pwd -P)"
# macOS leaves /private off when it tidies a path, and a picture writes ~ only for the same spelling.
home="${home#/private}"
xcodegen generate >/dev/null
# Without a build that worked, the last one would draw its old pictures.
if ! built="$(xcodebuild -project Graphitree.xcodeproj -scheme GraphitreeShots -configuration Debug -derivedDataPath build.noindex COMPILER_INDEX_STORE_ENABLE=NO build 2>&1)"; then
  grep -E "error:|BUILD FAILED" <<<"$built" >&2 || true
  exit 1
fi
folder=(-dataDirectory "$home/Code/graphitree-data")
for argument in "$@"; do [ "$argument" != "-dataDirectory" ] || folder=(); done
# Nothing from this shell is passed on: not your sign-ins, not your home folder.
env -i HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="${TMPDIR:-/tmp}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  build.noindex/Build/Products/Debug/GraphitreeShots "$@" ${folder[@]+"${folder[@]}"}
