#!/bin/sh
# Renders the flat PNGs of the icon from the SVG layers: the 512 px icon for
# the README and the social preview. Developer tool; run.sh does not need it
# (actool builds the app icon from Leyline.icon). Needs rsvg-convert and
# ImageMagick (brew install librsvg imagemagick). See README.md.
set -eu
here="$(cd "$(dirname "$0")" && pwd -P)"
out="$here/../../../docs/images"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

# The layers stacked, 1024 px, unmasked.
compose() {
  rsvg-convert -w "$1" -h "$1" "$here/layers/background.svg" -o "$work/bg.png"
  rsvg-convert -w "$1" -h "$1" "$here/layers/lines.svg" -o "$work/routes.png"
  rsvg-convert -w "$1" -h "$1" "$here/layers/nodes.svg" -o "$work/devices.png"
  magick "$work/bg.png" "$work/routes.png" -composite "$work/devices.png" -composite "$2"
}

# macOS icon grid: an 824 px rounded square (radius 185) centred in 1024 px.
shape() { # size in, size out
  magick -size 1024x1024 xc:none -fill white \
    -draw "roundrectangle 100,100 923,923 185,185" "$work/mask.png"
  magick "$1" "$work/mask.png" -alpha off -compose CopyOpacity -composite "$2"
}

compose 1024 "$work/flat.png"
shape "$work/flat.png" "$work/shaped.png"
magick "$work/shaped.png" -resize 512x512 "$out/icon-512.png"

# GitHub social preview: 1280x640, the icon on the background's dark indigo.
magick -size 1280x640 gradient:'#2E3A8C-#121A45' \
  \( "$work/shaped.png" -resize 560x560 \) -gravity center -composite \
  "$out/social-preview.png"
echo "Wrote $out/icon-512.png and $out/social-preview.png"
