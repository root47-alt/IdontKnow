#!/usr/bin/env bash
# Renders the store icon, thumbnails and badge pictures from the game's own 3D models.
# Needs: lune, Blender 4.2+ (set BLENDER=/path/to/blender if it is not on PATH),
# Python 3 with Pillow. Fetches the free Lilita One font (SIL OFL) on first run.
#     tools/render/make_store_art.sh        (SAMPLES=32 for a quick draft)
set -euo pipefail
cd "$(dirname "$0")/../.."

BLENDER="${BLENDER:-blender}"
SAMPLES="${SAMPLES:-64}"
FONTS=".cache/fonts"
FONT="$FONTS/LilitaOne-Regular.ttf"

if [ ! -f "$FONT" ]; then
	echo "Fetching the Lilita One font..."
	tmp="$(mktemp -d)"
	git clone --quiet --depth 1 --filter=blob:none --sparse https://github.com/google/fonts "$tmp/fonts"
	git -C "$tmp/fonts" sparse-checkout set ofl/lilitaone >/dev/null
	mkdir -p "$FONTS"
	cp "$tmp/fonts/ofl/lilitaone/LilitaOne-Regular.ttf" "$tmp/fonts/ofl/lilitaone/OFL.txt" "$FONTS/"
	rm -rf "$tmp"
fi

[ -f build/SlimeFactoryTycoon.rbxl ] || tools/build.sh
lune run tools/export_scene.luau build/SlimeFactoryTycoon.rbxl build/scene.json

render() {
	"$BLENDER" -b --factory-startup -P tools/render/render_scene.py -- \
		--scene build/scene.json --shot "$1" --out "build/renders/$1.png" \
		--size "$2" --samples "$SAMPLES" --font "$FONT" | grep -E "Rendered|Error|error" || true
	[ -f "build/renders/$1.png" ] || { echo "Render of $1 failed"; exit 1; }
}
# Thumbnails 1-4, the event picture, then the pictures the badges are cut from.
for shot in factory upgrade rebirth friends weekend machines hub aerial; do
	render "$shot" 1920x1080
done
render icon 1024x1024
render mascot 1024x1024

python3 tools/render/overlay.py --fonts "$FONTS" --renders build/renders --out store --tiles build/tiles
python3 tools/render/badges.py --fonts "$FONTS" --renders build/renders --out store/badges
echo "Done: store/icon.png, store/thumbnail_*.png and store/badges/*.png"
echo "Check build/tiles/*.png: the same pictures at the sizes Roblox shows them."
