#!/usr/bin/env python3
"""Link each button of the persistent level ("Facility") to the map layer
drawn under it, as `layer = "..."` in buttons.lua.

A persistent-level button (a door keypad, say) often sits on the floor of an
area level, or of a part whose box is far bigger than its floor. The mod
shows a button only while its layer is revealed; without this link it takes
the smallest part box around the button, which can be revealed while the
floor under the button is not (a keypad alone on an empty map).

Run after render_world_map.py (part names can change with a render):
  tools/marker_layers.py mod/AbioticMap/Scripts/buttons.lua \
      mod/AbioticMap/Scripts/worldmap.lua mod/AbioticMap/worldmap
"""
import re
import sys
from pathlib import Path

from PIL import Image

RADIUS = 4      # px around the button that count as "under it"
Z_MARGIN = 400  # uu beyond a layer's height range


def layers(lua_path):
    t = Path(lua_path).read_text()
    uu = float(re.search(r'uu = ([\d.]+)', t).group(1))
    out = []
    for m in re.finditer(r'\{ level = "([^"]+)".*?file = "([^"]+)", u0 = ([-\d.]+), v0 = ([-\d.]+), '
                         r'w = (\d+), h = (\d+), zmin = ([-\d.]+), zmax = ([-\d.]+)', t):
        lv, f, u0, v0, w, h, z0, z1 = m.groups()
        out.append(dict(level=lv, file=f, u0=float(u0), v0=float(v0), w=int(w), h=int(h),
                        zmin=float(z0), zmax=float(z1), part=lv.startswith('Facility#')))
    return uu, out


def drawn_near(alpha, x, y):
    w, h = alpha.size
    for dy in range(-RADIUS, RADIUS + 1):
        for dx in range(-RADIUS, RADIUS + 1):
            if 0 <= x + dx < w and 0 <= y + dy < h and alpha.getpixel((x + dx, y + dy)) > 0:
                return True
    return False


def layer_under(uu, ls, png_dir, alphas, u, v, z):
    hits = []
    for l in ls:
        x, y = int((u - l['u0']) / uu), int((v - l['v0']) / uu)
        if not (-RADIUS <= x < l['w'] + RADIUS and -RADIUS <= y < l['h'] + RADIUS):
            continue
        if not (l['zmin'] - Z_MARGIN <= z <= l['zmax'] + Z_MARGIN):
            continue
        if l['file'] not in alphas:
            alphas[l['file']] = Image.open(Path(png_dir) / l['file']).convert('RGBA').getchannel('A')
        if drawn_near(alphas[l['file']], x, y):
            dz = max(l['zmin'] - z, 0, z - l['zmax'])
            hits.append((not l['part'], dz, l['level']))   # its own level's parts first, then nearest in height
    return min(hits)[2] if hits else None


def main(buttons_lua, worldmap_lua, png_dir):
    uu, ls = layers(worldmap_lua)
    alphas = {}
    lines = Path(buttons_lua).read_text().splitlines(keepends=True)
    linked = 0
    for i, line in enumerate(lines):
        if 'level = "Facility"' not in line:
            continue
        line = re.sub(r', layer = "[^"]*"', '', line)
        u, v, z = (float(re.search(r'\b%s = ([-\d.]+)' % k, line).group(1)) for k in 'uvz')
        lv = layer_under(uu, ls, png_dir, alphas, u, v, z)
        if lv:
            line = line.replace('level = "Facility"', 'level = "Facility", layer = "%s"' % lv)
            linked += 1
        lines[i] = line
    Path(buttons_lua).write_text(''.join(lines))
    print('%d persistent-level buttons linked to the layer under them' % linked)


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
