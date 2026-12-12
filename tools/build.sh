#!/usr/bin/env bash
# Rebuilds the game and runs every check. Needs: lune, rojo, selene, stylua and
# (optionally) luau-lsp on PATH. Run from anywhere:
#     tools/build.sh
set -euo pipefail

cd "$(dirname "$0")/.."

PLACE="build/SlimeFactoryTycoon.rbxl"
DEFS="${LUAU_DEFS:-.cache/globalTypes.d.luau}"

step() { printf '\n==> %s\n' "$1"; }

step "Building the world, plots and item models (assets/*.rbxm)"
lune run tools/build_world.luau

step "Building the place file"
mkdir -p build
rojo build default.project.json -o "$PLACE"
rojo sourcemap default.project.json -o sourcemap.json

step "Checking formatting"
# A stylua built without Luau support skips every .luau file and still
# passes, so first make sure this one can read Luau.
if printf 'local x: number = 1\nreturn x\n' | stylua --check --syntax Luau - >/dev/null 2>&1; then
	stylua --check src/ tools/ tests/
	echo "Formatting is clean."
else
	echo "Skipped: this stylua can't read Luau files. Install a release from"
	echo "https://github.com/JohnnyMorganz/StyLua/releases (or: cargo install stylua --features luau)."
fi

step "Linting"
selene src/

step "Type checking (strict)"
if command -v luau-lsp >/dev/null 2>&1; then
	if [ ! -f "$DEFS" ]; then
		echo "Fetching Roblox type definitions..."
		mkdir -p "$(dirname "$DEFS")"
		tmp="$(mktemp -d)"
		if git clone --quiet --depth 1 --filter=blob:none --sparse https://github.com/JohnnyMorganz/luau-lsp "$tmp/luau-lsp" &&
			git -C "$tmp/luau-lsp" sparse-checkout set scripts >/dev/null 2>&1; then
			cp "$tmp/luau-lsp/scripts/globalTypes.d.luau" "$DEFS"
		fi
		rm -rf "$tmp"
	fi
	if [ -f "$DEFS" ]; then
		output="$(luau-lsp analyze --platform=roblox --definitions="$DEFS" --sourcemap=sourcemap.json src/ 2>&1 || true)"
		errors="$(printf '%s\n' "$output" | grep -E '\.luau.*(TypeError|SyntaxError)' || true)"
		if [ -n "$errors" ]; then
			printf '%s\n' "$errors"
			exit 1
		fi
		echo "No type errors."
	else
		echo "Skipped: could not get the Roblox type definitions (set LUAU_DEFS)."
	fi
else
	echo "Skipped: luau-lsp is not installed."
fi

step "Unit tests"
lune run tests/run.luau

step "Store items tool (against a fake Roblox API on this machine)"
lune run tests/store_items.luau

step "Pacing (a bot plays 30 rebirths, free and with 2x Cash)"
lune run tests/pacing.luau

step "Verifying the place file"
lune run tools/verify_place.luau "$PLACE"

if [ "${SKIP_PLAYTESTS:-0}" != "1" ]; then
	step "Playtests (simulated servers and players; takes a few minutes, SKIP_PLAYTESTS=1 skips)"
	lune run tests/playtest.luau
fi

cp "$PLACE" SlimeFactoryTycoon.rbxl
step "Done: SlimeFactoryTycoon.rbxl is ready to open in Roblox Studio"

# A warning, not a failure: IDs are 0 until the items exist on Roblox.
echo
lune run tools/create_store_items.luau --check-ids
