#!/bin/bash
# Clears what building, checking and releasing left on this Mac: the build folder, the lab's build
# output, older disk images, and what checks that were stopped left behind. All of it can be made or
# downloaded again, except an older version's symbols, which only its crash reports need.
# Scripts/release.sh runs this once a release is out.
#
# dist/ keeps the three newest versions, with their symbols, so there's a way back without GitHub
# (docs/developing.md › Going back). Three, because a bad release and its fix take two. An older disk
# image goes only when GitHub has the same file.
#
# Usage:
#   Scripts/clean.sh             clear them
#   Scripts/clean.sh --dry-run   say what would go, and clear nothing
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cd "$(dirname "$0")/.."

DRY_RUN=0
case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
  *) echo "Unknown option: $1. See Scripts/clean.sh --help." >&2; exit 2 ;;
esac

clear_away() { # <what it is> <path>...
  local what="$1" size; shift
  [[ $# -gt 0 ]] || return 0
  size=$(du -shc "$@" 2>/dev/null | tail -1 | cut -f1 | tr -d ' ' || true)
  if [[ $DRY_RUN -eq 0 ]]; then
    # Some checks make folders nobody can write in.
    chmod -R u+rwX "$@" 2>/dev/null || true
    rm -rf "$@" || { echo "  Couldn't clear all of: $what" >&2; return 0; }
  fi
  echo "  $size  $what"
}
echo "$([[ $DRY_RUN -eq 1 ]] && echo "Would clear" || echo "Cleared"):"

for folder in build.noindex playground/dist playground/dist-app; do
  if [[ -d "$folder" ]]; then clear_away "$folder" "$folder"; fi
done

REPO=$(sed -n 's#^ *SUFeedURL: *https://github\.com/\([^/]*/[^/]*\)/releases/.*#\1#p' project.yml)
kept=()
seen=0
for version in $(ls dist 2>/dev/null | sed -n 's/^Graphitree-\([0-9.]*\)\.dmg$/\1/p' | sort -Vr); do
  image="dist/Graphitree-$version.dmg"
  seen=$((seen + 1))
  if [[ $seen -le 3 ]]; then kept+=("$version"); continue; fi
  there=$(gh release view "v$version" --repo "$REPO" --json assets -q ".assets[] | select(.name == \"$(basename "$image")\") | .digest" 2>/dev/null || true)
  if [[ "$there" != "sha256:$(shasum -a 256 "$image" | cut -d' ' -f1)" ]]; then
    kept+=("$version (GitHub doesn't have the same file, or couldn't be asked)")
    continue
  fi
  files=("$image")
  for beside in "$image.sha256" "dist/Graphitree-$version.symbols.zip"; do
    if [[ -e "$beside" ]]; then files+=("$beside"); fi
  done
  clear_away "Graphitree $version, which GitHub has" "${files[@]}"
done

# Each check removes its own. These are from runs that crashed or were stopped, so not from the last
# hour, when one could be running. graphitree-codegraph- is the app's own, which it may be using.
id='????????-????-????-????-????????????'
leftovers=()
while IFS= read -r -d '' path; do leftovers+=("$path"); done < <(
  find "${TMPDIR:-/tmp}" -maxdepth 1 \( -name "graphitree-*-$id*" -o -name "gstudio-$id" \) ! -name 'graphitree-codegraph-*' -mmin +60 -print0 2>/dev/null
  find "$HOME/Library/Preferences" -maxdepth 1 -name "graphitree-*-$id.plist" -mmin +60 -print0 2>/dev/null)
if [[ ${#leftovers[@]} -gt 0 ]]; then clear_away "${#leftovers[@]} leftovers of stopped checks" "${leftovers[@]}"; fi

for version in ${kept[@]+"${kept[@]}"}; do echo "Kept in dist/: Graphitree $version"; done
