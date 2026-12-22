# Leyline app icon

A centre node joined by three straight lines to three nodes: you and your
devices. Dark indigo background, teal and light-blue routes, white centre.

## Source of truth

The vector layers in `layers/` are unmasked 1024 × 1024 px squares, as the
[HIG "App icons"](https://developer.apple.com/design/human-interface-guidelines/app-icons)
asks (*Layer design*, *Specifications*):

| Layer | File | Icon Composer |
|---|---|---|
| Background | `layers/background.svg` | The document's fill: a linear gradient, so the system lights it. The SVG is the flat reference and feeds `render.sh`. |
| Routes | `layers/lines.svg` | Group "Routes", lower |
| Devices | `layers/nodes.svg` | Group "Devices", upper |

`Leyline.icon` is the Icon Composer document: `icon.json` plus copies of
`lines.svg` and `nodes.svg` in `Assets/`. Edit the layers in `layers/`, copy
both files into `Leyline.icon/Assets/` and check that the two copies match.
Open `Leyline.icon` in Icon Composer (Xcode, *Open Developer Tool*) to preview
the appearances. It has a default and a dark fill, and the system derives clear
and tinted from the layers.

## Design choices

- Equal outer nodes on a circle around the centre node (three at 120°), so the
  mark is symmetric. The centre sits at y = 547 and the arms are 258 px
  long, so the bounding box (y 214 to 751) is centred at y = 482, a little
  above the middle, which looks centred for a mark that points up.
- Strokes are 61 px and nodes 75 px (centre 92 px). At 16 px the stroke is
  0.95 px and the centre node is 2.9 px wide.
- Filled shapes only, no text, no custom shadows, bevels or glows (*Visual effects*).
- Colours in sRGB: background #2E3A8C to #121A45, routes #5EE7D0 to #9FD0FF,
  nodes #5EE7D0, #9FD0FF and white. The dark background stays visible on a
  dark desktop and the light elements on a light one (*Appearances*).
- Nothing is traced from other icons. No Apple assets or SF Symbols are used.
  The artwork is the project's own, under the repository licence.

## Build

`run.sh` calls `build.sh`, which compiles `Leyline.icon` with `actool` into
`Assets.car` and `Leyline.icns`. They go to `Contents/Resources`, and
`Info.plist` gets `CFBundleIconFile` and `CFBundleIconName` (both `Leyline`).
Nothing generated is committed. `actool` is part of the Xcode that the build
already needs.

`actool` compiles an Icon Composer document without an Xcode project: checked
on Xcode 27.2 (actool 25408) on 2026-12-04, with SVG layers, a gradient fill
and a dark fill specialisation. Apple's pages on
[Creating your app icon using Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
describe the document. The `icon.json` fields used here match Xcode's own
template, plus the documented `fill-specializations`.

## Images for the repository

`render.sh` writes `docs/images/icon-512.png` (README) and
`docs/images/social-preview.png` (1280 × 640, for GitHub's repository settings,
*Social preview*). They are flat renders of the layers on the macOS icon grid
(824 px rounded square, radius 185), without Liquid Glass. They are committed,
so nothing at build time needs a renderer. `render.sh` needs `rsvg-convert`
and ImageMagick (`brew install librsvg imagemagick`).
