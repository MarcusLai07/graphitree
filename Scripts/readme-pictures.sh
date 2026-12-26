#!/bin/bash
# Draws the front page's film of the map, its "how it works" picture and the card for shared links
# again, into docs/images, from made-up projects. Needs ffmpeg, webp and librsvg from Homebrew.
# Usage: Scripts/readme-pictures.sh
#
# The card, social.png, shows on shared links once it's uploaded in GitHub's Settings › Social preview.
# The page's other pictures are screens: `Scripts/shot.sh notes`, `workflow`, `playbook` and `usage`,
# with made-up data put in the made-up home first, cut to the part that matters.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cd "$(dirname "$0")/.."
images=docs/images
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/drawn" "$work/film"

Scripts/shot.sh film "$work/drawn" -scale 2
Scripts/shot.sh card "$PWD/$images/social.png" -cardMap "$work/drawn/map.png"

# Each level fades into the next, and the last into the first, so the film can go round.
fade=0.3 rate=15
length() { ls "$work/drawn/$1-"*.png | wc -l; }
inputs=() steps="" from="[0]" at=0
for level in 0 1 2 3 0; do inputs+=(-framerate $rate -i "$work/drawn/$level-%03d.png"); done
for next in 1 2 3 4; do
  at=$(echo "$at + $(length $((next - 1))) / $rate - $fade" | bc -l)
  steps+="$from[$next]xfade=fade:duration=$fade:offset=$at[f$next];"
  from="[f$next]"
done
ffmpeg -v error -y "${inputs[@]}" -filter_complex \
  "${steps}${from}trim=start=$fade:end=$(echo "$at + $fade" | bc -l),setpts=PTS-STARTPTS,scale=1440:-1:flags=lanczos" -r $rate "$work/film/%03d.png"
# Every frame whole (-kmax 1): otherwise the encoder skips changes it takes for too small to see, and
# the glows leave streaks behind them in the dark.
img2webp -loop 0 -kmin 0 -kmax 1 -lossy -q 78 -m 4 -d 67 "$work/film/"*.png -o "$images/map.webp" >/dev/null
for shape in "wide 1676" "tall 840"; do
  read -r name width <<<"$shape"
  python3 Scripts/readme-diagram.py "$name" "$work/$name" "$width"
  img2webp -loop 0 -lossy -q 84 -m 4 -d 67 "$work/$name/"*.png -o "$images/how-it-works-$name.webp" >/dev/null
  cwebp -quiet -q 90 "$work/$name/030.png" -o "$images/how-it-works-$name-still.webp"
done
# The stills are for people who have asked their computer for less motion.
cwebp -quiet -q 88 "$work/film/012.png" -o "$images/map-still.webp"
du -h "$images/"*.webp "$images/social.png"
