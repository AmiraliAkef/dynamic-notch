#!/bin/zsh
# Regenerates every app icon from the Drop artwork in DynamicNotchIcons/:
#
# - Resources/AppIcon.icon, for macOS 26+ (Icon Composer format). Two flat
#   layers over a gradient; macOS adds the shape, shadow and glass itself.
# - DynamicNotchIcons/AppIcon.appiconset, the classic icon for older macOS.
# - The iPhone app's icon (default, dark and tinted).
#
# Run this after editing the artwork; build.sh compiles the result.
set -euo pipefail
cd "${0:A:h}/.."

ART=DynamicNotchIcons
ICON=Resources/AppIcon.icon
IOS=iOS/App/Assets.xcassets/AppIcon.appiconset
WORK=$(mktemp -d)
trap 'rm -rf $WORK' EXIT

mkdir -p $ICON/Assets
cp $ART/layer-1-notch.svg $ART/layer-2-dot.svg $ICON/Assets/
# Layers are listed front to back. The notch has no glass so it stays pure
# black; tinted icons keep the dot brightest.
cat > $ICON/icon.json <<'JSON'
{
  "fill-specializations" : [
    {
      "value" : {
        "linear-gradient" : [ "srgb:1.00000,1.00000,1.00000,1.00000", "srgb:0.83529,0.85098,0.87843,1.00000" ],
        "orientation" : { "start" : { "x" : 0.5, "y" : 0 }, "stop" : { "x" : 0.5, "y" : 1 } }
      }
    },
    {
      "appearance" : "dark",
      "value" : {
        "linear-gradient" : [ "srgb:0.29020,0.29412,0.31373,1.00000", "srgb:0.11373,0.11373,0.12549,1.00000" ],
        "orientation" : { "start" : { "x" : 0.5, "y" : 0 }, "stop" : { "x" : 0.5, "y" : 1 } }
      }
    }
  ],
  "groups" : [
    {
      "layers" : [
        {
          "fill-specializations" : [
            { "appearance" : "tinted", "value" : { "solid" : "srgb:1.00000,1.00000,1.00000,1.00000" } }
          ],
          "glass" : true,
          "image-name" : "layer-2-dot.svg",
          "name" : "Dot"
        }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    },
    {
      "layers" : [
        { "glass" : false, "image-name" : "layer-1-notch.svg", "name" : "Notch" }
      ],
      "shadow" : { "kind" : "none", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    }
  ],
  "supported-platforms" : { "squares" : [ "macOS" ] }
}
JSON

for set in light:AppIcon dark:AppIcon-Dark; do
  for size in 16 32 128 256 512; do
    out=$ART/${set#*:}.appiconset/icon_${size}x${size}
    sips -z $size $size $ART/Drop-${set%:*}-rounded.png --out $out.png >/dev/null
    sips -z $((size * 2)) $((size * 2)) $ART/Drop-${set%:*}-rounded.png --out $out@2x.png >/dev/null
  done
done

# iOS colours the tinted icon itself, from a greyscale picture.
{
  echo '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
  echo '<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#4A4A4A"/><stop offset="1" stop-color="#1D1D1D"/></linearGradient></defs>'
  echo '<rect width="1024" height="1024" fill="url(#g)"/>'
  grep -oh '<path.*/>' $ART/layer-1-notch.svg
  grep -oh '<circle.*/>' $ART/layer-2-dot.svg | sed 's/#FF9F0A/#FFFFFF/'
  echo '</svg>'
} > $WORK/tinted.svg
qlmanage -t -s 1024 -o $WORK $WORK/tinted.svg >/dev/null 2>&1
[[ -f $WORK/tinted.svg.png ]] || { echo "error: couldn't render the tinted icon" >&2; exit 1; }
cp $WORK/tinted.svg.png $IOS/AppIcon-Tinted.png
cp $ART/Drop-light-square.png $IOS/AppIcon.png
cp $ART/Drop-dark-square.png $IOS/AppIcon-Dark.png
echo "Wrote $ICON, the classic icon set and the iOS app icon"
