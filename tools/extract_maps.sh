#!/usr/bin/env bash
# Research helper (not needed to use the mod): extract the map pamphlet DataTable and
# map textures from the game's IoStore paks with retoc, and decode them to PNG.
# Output goes to tools/out/ (gitignored; game assets are never committed).
#   usage: tools/extract_maps.sh /path/to/retoc [Paks dir]
set -euo pipefail
RETOC="${1:?path to retoc binary (https://github.com/trumank/retoc)}"
PAKS="${2:-$HOME/.local/share/Steam/steamapps/common/AbioticFactor/AbioticFactor/Content/Paks}"
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$HERE/out"
mkdir -p "$OUT/png"
for f in DataTables/Environment/DT_MapPamphlets DataTables/DT_Levels Facility/T_Office Facility/Map_ Facility/map_labs \
         Textures/GUI/Icons/icon_arrow_left; do
    "$RETOC" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "$f" "$PAKS" "$OUT/legacy"
done
python3 -I "$HERE/dt_maps.py" "$OUT/legacy/AbioticFactor/Content/Blueprints/DataTables/Environment/DT_MapPamphlets" "$HERE"
find "$OUT/legacy" -name '*.uexp' | while read -r u; do
    b="${u%.uexp}"; grep -q PF_ "$u" 2>/dev/null || continue
    python3 -I "$HERE/tex2png.py" "$b" "$OUT/png/$(basename "$b").png" || true
done
