#!/usr/bin/env bash
# Build release zips for players into dist/. Publishes nothing.
#
#   tools/make_release.sh [--allow-dirty] [--version V]
#
# Writes two zips:
#   dist/AbioticMap-V.zip          the mod, install.sh, INSTALL.md and LICENSE (UE4SS not included)
#   dist/AbioticMap-V-full.zip     the same plus Win64/: UE4SS v3.0.1-553-gc68f4f7, already
#                                  set up for this game (HookLoadMap = 0, mods.txt), with the
#                                  mod inside. Players copy Win64/ over the game's Win64 folder.
# Only files tracked by git go in (no visited.lua, waypoints.lua, bed.lua, keypads.lua, deathbags.lua or npcs.lua).
# The full zip is built by running install.sh against an empty staging folder,
# so it matches what install.sh does on Linux.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALLOW_DIRTY=0; VERSION=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --allow-dirty) ALLOW_DIRTY=1 ;;
        --version) VERSION="$2"; shift ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

cd "$REPO"
if [[ $ALLOW_DIRTY -eq 0 && -n "$(git status --porcelain)" ]]; then
    echo "ERROR: uncommitted changes; commit them or pass --allow-dirty" >&2; exit 1
fi
[[ -n "$VERSION" ]] || VERSION="$(date +%Y%m%d)-$(git rev-parse --short HEAD)"
NAME="AbioticMap-$VERSION"
DIST="$REPO/dist"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# Tracked files only, as committed (or as in the work tree with --allow-dirty).
mkdir -p "$STAGE/$NAME"
git ls-files -z mod/AbioticMap install.sh INSTALL.md LICENSE | while IFS= read -r -d '' f; do
    mkdir -p "$STAGE/$NAME/$(dirname "$f")"
    cp -p "$f" "$STAGE/$NAME/$f"
done
[[ -f "$STAGE/$NAME/INSTALL.md" && -f "$STAGE/$NAME/LICENSE" ]] || { echo "ERROR: INSTALL.md or LICENSE is not tracked" >&2; exit 1; }
printf '%s\n' "$VERSION" >"$STAGE/$NAME/VERSION.txt"

mkdir -p "$DIST"
rm -f "$DIST/$NAME.zip" "$DIST/$NAME-full.zip"
(cd "$STAGE" && zip -qr -X "$DIST/$NAME.zip" "$NAME")

# Full zip: UE4SS set up by install.sh in a fake game folder.
W="$STAGE/$NAME/Win64"
mkdir -p "$W"
touch "$W/AbioticFactor-Win64-Shipping.exe"
ABIOTIC_MAP_SKIP_RUNNING_CHECK=1 "$STAGE/$NAME/install.sh" --game-dir "$W" >/dev/null
rm -f "$W/AbioticFactor-Win64-Shipping.exe" "$W/ue4ss/abiotic-map-install-manifest.txt"
grep -q '^HookLoadMap[[:space:]]*=[[:space:]]*0' "$W/ue4ss/UE4SS-settings.ini"
[[ -f "$W/ue4ss/Mods/AbioticMap/Scripts/main.lua" && -f "$W/dwmapi.dll" && -f "$W/ue4ss/LICENSE" ]]
(cd "$STAGE" && zip -qr -X "$DIST/$NAME-full.zip" "$NAME")

ls -l "$DIST/$NAME.zip" "$DIST/$NAME-full.zip"
