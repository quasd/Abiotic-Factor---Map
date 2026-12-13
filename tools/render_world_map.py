"""Render the seamless facility map from level geometry.

    python3 tools/render_world_map.py --meshes DIR --bounds FILE --levels FILE \
        --out mod/AbioticMap/worldmap [--uu 16] [--preview preview.png]

Inputs are the same as for fit_map_transform.py: <Level>.tsv files from
level_points.py (mesh, world location, 3x3 axes), mesh_bounds.py output and
level_transforms.py output. Nothing here comes from the paper maps.

Every streamed facility level becomes one transparent PNG layer, drawn in a
shared frame: map u = -Y, v = X (world units), so north on the map matches the
game's own paper maps (they are drawn at about 90 degrees). Floors are the flat
slabs (as in the calibration fit); walls are thin upright boxes at least 2 m
tall. A layer is a filled floor plan in its sector's tint, a lighter rim, the
walls in pale grey and a soft dark halo, so layers can overlap.

The persistent level ("Facility": tunnels, tram stations, halls between
sectors) is split into connected floor parts, layers Facility#1.. with files
Facility_partNN.png and `part = true`.

Writes <out>/<Level>.png and <out>/../Scripts/worldmap.lua (layer placement,
height range, sector row, label anchor per row).
"""
import argparse
import colorsys
import glob
import os
import re
import sys

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fit_map_transform import load_bounds, load_level_transforms  # noqa: E402
from palette_png import save_layer_png  # noqa: E402

# Level -> map row, in the same order as Config.LevelToMap (first prefix wins).
LEVEL_TO_ROW = [
    ('Facility_Office1', 'Map_Office1'), ('Facility_Office2', 'Map_Office2'),
    ('Facility_Office3', 'Map_Office3'), ('Facility_MF', 'Map_MF'),
    ('Facility_Pens', 'Map_Pens'), ('Facility_Labs', 'Map_Lab'),
    ('Facility_Containment', 'Map_Lab'), ('Facility_Security', 'Map_Security'),
    ('Facility_Dam', 'Map_Dam'), ('Facility_Reservoir', 'Map_Dam'),
    ('Facility_Plant', 'Map_Reactors'), ('Facility_Residence', 'Map_Residence'),
]
# Floor tint hue per row (unmapped levels are neutral).
ROW_HUE = {
    'Map_Office1': 0.55, 'Map_Office2': 0.58, 'Map_Office3': 0.61, 'Map_MF': 0.08,
    'Map_Pens': 0.30, 'Map_Lab': 0.75, 'Map_Security': 0.0, 'Map_Dam': 0.50,
    'Map_Reactors': 0.13, 'Map_Residence': 0.88,
}
MAX_MESH = 4000.0      # boxes wider than this (terrain, sky, cliffs) are dropped
WALL_MIN_H = 200.0     # walls: upright, thin, at least this tall
# The game's hallway floor tiles are 3.4 m wide and 0.9 m thick (too thick for
# the slab test) and are often stretched far past MAX_MESH; they are floors
# of the area levels.
FLOOR_MESH = 'HallwayFloor'
FLOOR_MESH_MAX_THICK = 120.0
# Rocks are cave floor in the cave levels, but in the persistent level they are
# the cliffs and arches above the tram tunnels: drawn there they make stray slabs.
ROCK_MESH = 'Rock'
# Office wall panels laid flat and scaled up (to 85 m) are the floor of big
# halls: they pass the size limit if more walls stand on them than hang under
# them (most are ceilings). In the persistent level they do not join parts
# (see split_parts).
PANEL_MESH = 'SM_Wall_Office_'
PANEL_WALL_DZ = (150.0, 1500.0)   # a wall starts / ends within this of the panel


def inside_quad(q, pts):
    """Points inside a convex quad (either winding)."""
    side = []
    for i in range(4):
        e, d = q[(i + 1) % 4] - q[i], pts - q[i]
        side.append(e[0] * d[:, 1] - e[1] * d[:, 0])
    side = np.stack(side, 1)
    return (side >= 0).all(1) | (side <= 0).all(1)


def is_floor_panel(quad, z, walls):
    """More walls stand on the panel than hang under it."""
    if not walls:
        return False
    c = np.array([w[0].mean(0) for w in walls])
    lo = np.array([w[1] for w in walls])
    hi = np.array([w[2] for w in walls])
    near, far = PANEL_WALL_DZ
    ins = inside_quad(quad, c)
    above = (ins & (lo >= z - near) & (lo < z + far)).sum()
    below = (ins & (hi <= z + near) & (hi > z - far)).sum()
    return above > below


def row_for(level):
    for prefix, row in LEVEL_TO_ROW:
        if level.startswith(prefix):
            return row
    return None


def face(axis):
    """Corner indexes (of the 8, sx * 4 + sy * 2 + sz) of the box face across
    local axis 'axis', in order around it."""
    a, b = [i for i in range(3) if i != axis]
    idx = []
    for sa, sb in ((0, 0), (0, 1), (1, 1), (1, 0)):
        bits = [0, 0, 0]
        bits[a], bits[b] = sa, sb
        idx.append(bits[0] * 4 + bits[1] * 2 + bits[2])
    return idx


def classify(meshdir, bounds, level_tf):
    """level -> {'floor': [(quad, ztop)], 'wall': [quad]} in map coordinates
    (u = -Y, v = X); quads are 4x2 arrays (bottom face of the box)."""
    out = {}
    files = glob.glob(os.path.join(meshdir, 'Facility.tsv')) + glob.glob(os.path.join(meshdir, 'Facility_*.tsv'))
    for f in sorted(files):
        lv = os.path.basename(f)[:-4]
        lrot, lt = level_tf.get(lv, (np.eye(3), np.zeros(3)))
        floors, walls, loose = [], [], set()
        for line in open(f):
            r = line.rstrip('\n').split('\t')
            b = bounds.get(r[0])
            if b is None:
                continue
            t = np.array(r[1:4], float)
            ax = np.array(r[4:13], float).reshape(3, 3)
            o, e = b
            ext = [np.linalg.norm(ax[i]) * e[i] for i in range(3)]
            # (not in the persistent level: its hallways would join its parts into one)
            named = FLOOR_MESH in r[0] and lv != 'Facility'
            big = max(ext) * 2 > MAX_MESH and not named   # (a big panel: floor only)
            if big and PANEL_MESH not in r[0]:
                continue
            if lv == 'Facility' and ROCK_MESH in r[0].rsplit('/', 1)[-1]:
                continue
            c = np.array([t + (o + e * (sx, sy, sz)) @ ax
                          for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]) @ lrot + lt
            s = sorted(ext)
            thin = int(np.argmin(ext))
            ups = [abs((ax[i] @ lrot)[2]) / max(np.linalg.norm(ax[i]), 1e-9) for i in range(3)]
            up = ups[thin]

            def outline(axis):   # the box face across a local axis, in map coordinates
                q = c[face(axis)][:, :2]
                return np.stack([-q[:, 1], q[:, 0]], 1)
            # (meshes are often placed on their side: a wall panel laid flat as a
            # floor, a rock; the outline is the face across the thin or the upright
            # axis, not always local Z)
            if up > 0.9 and s[1] >= 50 and (s[0] < 0.25 * s[1] or (named and 2 * s[0] <= FLOOR_MESH_MAX_THICK)):
                if big:
                    loose.add(len(floors))
                floors.append((outline(thin), c[:, 2].max()))
            elif not big and up < 0.2 and s[0] < 60 and np.ptp(c[:, 2]) >= WALL_MIN_H and s[2] >= 100:
                walls.append((outline(int(np.argmax(ups))), c[:, 2].min(), c[:, 2].max()))
        if loose:   # big panels: only real floors stay
            keep = [i for i, f in enumerate(floors) if i not in loose or is_floor_panel(f[0], f[1], walls)]
            loose = {k for k, i in enumerate(keep) if i in loose}
            floors = [floors[i] for i in keep]
        if floors:
            out[lv] = {'floor': floors, 'wall': walls, 'loose': loose}
    return out


PART_GAP = 200.0       # persistent-level floors closer than this form one part
PART_MIN_AREA = 20e4   # parts with less floor (cm^2) are dropped as strays


def split_parts(geo, uu):
    """The persistent level ("Facility") holds the connecting geometry: tunnels,
    tram stations, halls between sectors. Split it into connected floor parts,
    each its own layer, so the mod can reveal them one by one.
    Loose floors (huge hall panels) do not join parts: each goes to the part
    it overlaps most, and those over no part form parts of their own."""
    q = np.concatenate([f[0] for f in geo['floor']])
    lo = q.min(0) - 2 * PART_GAP
    W, H = np.ceil((q.max(0) + 2 * PART_GAP - lo) / uu).astype(int)
    loose = geo.get('loose', set())
    grow = max(1, int(PART_GAP / uu))

    def raster(floors):
        m = Image.new('L', (W, H), 0)
        d = ImageDraw.Draw(m)
        for quad, _ in floors:
            d.polygon([tuple(p) for p in (quad - lo) / uu], fill=255)
        return np.asarray(m) > 0
    fixed = [f for i, f in enumerate(geo['floor']) if i not in loose]
    floor = raster(fixed)
    lab, n = ndimage.label(ndimage.binary_dilation(floor, iterations=grow))
    # A loose floor joins the part it overlaps most (its pixels take that
    # label, so walls on it follow); loose floors over no part are labelled
    # among themselves.
    alone, home = [], {}
    for i in sorted(loose):
        m = raster([geo['floor'][i]])
        under = lab[m]
        under = under[under > 0]
        if under.size:
            home[i] = int(np.bincount(under).argmax())
            lab[m & (lab == 0)] = home[i]
        else:
            alone.append(i)
    if alone:
        lab2, n2 = ndimage.label(ndimage.binary_dilation(raster([geo['floor'][i] for i in alone]), iterations=grow) & (lab == 0))
        lab = np.where(lab2 > 0, lab2 + n, lab)
        n += n2
    if loose:
        floor = floor | raster([geo['floor'][i] for i in loose])

    def part_of(quad):
        c = ((quad.mean(0) - lo) / uu).astype(int)
        return lab[min(max(c[1], 0), H - 1), min(max(c[0], 0), W - 1)]
    parts = {}
    for i, f in enumerate(geo['floor']):
        parts.setdefault(home.get(i) or part_of(f[0]), {'floor': [], 'wall': []})['floor'].append(f)
    for w in geo['wall']:
        k = part_of(w[0])
        if k in parts:
            parts[k]['wall'].append(w)
    area = ndimage.sum(floor, lab, range(n + 1)) * uu * uu
    keep = [g for k, g in parts.items() if k and area[k] >= PART_MIN_AREA]
    # stable order: west to east, then north to south
    keep.sort(key=lambda g: tuple(np.round(np.concatenate([f[0] for f in g['floor']]).mean(0) / 1000)))
    return keep


NEAR_DIST = 300.0      # a part touches a level when their floors come this close
NEAR_DZ = 600.0        # ... and their height ranges overlap within this


def near_levels(layers, masks, uu):
    """part level -> streamed levels whose floor it touches (the mod reveals a
    part with them)."""
    res = {}
    grow = max(1, int(NEAR_DIST / uu))
    for lv, _, lo, W, H, zlo, zhi, _ in layers:
        if not lv.startswith('Facility#'):
            continue
        fp = ndimage.binary_dilation(np.pad(masks[lv][0], grow), iterations=grow)
        lo_p = lo - grow * uu
        hits = []
        for ov, _, olo, OW, OH, ozlo, ozhi, _ in layers:
            if ov.startswith('Facility#') or ozlo - NEAR_DZ > zhi or zlo - NEAR_DZ > ozhi:
                continue
            fo = masks[ov][0]
            dx, dy = np.round((olo - lo_p) / uu).astype(int)   # other mask's origin in part pixels
            x0, y0 = max(dx, 0), max(dy, 0)
            x1, y1 = min(dx + fo.shape[1], fp.shape[1]), min(dy + fo.shape[0], fp.shape[0])
            if x1 <= x0 or y1 <= y0:
                continue
            if (fp[y0:y1, x0:x1] & fo[y0 - dy:y1 - dy, x0 - dx:x1 - dx]).any():
                hits.append(ov)
        res[lv] = sorted(hits)
    return res


SUPERSAMPLE = 4      # draw each layer this many times finer, then average down (anti-aliasing)


def _grow(m, r):
    """Disc-shaped dilation by r pixels (round corners, unlike repeated 3x3 steps)."""
    return ndimage.distance_transform_edt(~m) <= r


def _shrink(m, r):
    return ndimage.distance_transform_edt(m) > r


def render_layer(geo, uu, hue):
    q = np.concatenate([f[0] for f in geo['floor']])
    # The whole floor plus room for the halo. (A 0.5-99.5 percentile box cut
    # the outer rooms of most levels off along straight lines.)
    lo = q.min(axis=0) - 400
    hi = q.max(axis=0) + 400
    W, H = np.ceil((hi - lo) / uu).astype(int)
    S = SUPERSAMPLE
    fu = uu / S                      # world units per fine pixel

    def P(quad):
        return [tuple(p) for p in (quad - lo) / fu]

    m = Image.new('L', (W * S, H * S), 0)
    d = ImageDraw.Draw(m)
    for quad, _ in geo['floor']:
        d.polygon(P(quad), fill=255)
    floor = np.asarray(m) > 0
    floor = ndimage.binary_fill_holes(_shrink(_grow(floor, 2 * S), 2 * S))
    floor = _grow(_shrink(floor, S), S)
    wm = Image.new('L', (W * S, H * S), 0)
    d = ImageDraw.Draw(wm)
    for quad, _, _ in geo['wall']:
        d.polygon(P(quad), fill=255, outline=255)
    # Thicken by half a map pixel so thin walls do not fade out when averaged down.
    walls = _grow(np.asarray(wm) > 0, S // 2) & _grow(floor, S)
    rim = floor & ~_shrink(floor, 2 * S)

    if hue is None:
        fc = np.array([62, 70, 74])
        rc = np.array([150, 160, 165])
    else:
        fc = np.array(colorsys.hsv_to_rgb(hue, 0.32, 0.36)) * 255
        rc = np.array(colorsys.hsv_to_rgb(hue, 0.30, 0.72)) * 255
    # Premultiplied colour at the fine scale; the dark halo has rgb 0.
    rgba = np.zeros((H * S, W * S, 4), np.float32)
    halo = ndimage.gaussian_filter(_grow(floor, 3 * S).astype(np.float32), 2.0 * S)
    rgba[..., 3] = np.clip(halo * 0.75, 0, 1)
    for mask, col in ((floor, fc), (walls, (214, 224, 228)), (rim, rc)):
        rgba[mask, :3] = np.asarray(col, np.float32) / 255
        rgba[mask, 3] = 1
    del halo, walls, rim
    small = rgba.reshape(H, S, W, S, 4).mean(axis=(1, 3))
    alpha = small[..., 3:4]
    rgb = np.where(alpha > 0, small[..., :3] / np.maximum(alpha, 1e-6), 0)
    out = np.concatenate([rgb, alpha], axis=2)
    return Image.fromarray(np.round(out * 255).astype(np.uint8), 'RGBA'), lo, (W, H), coarse_floor(geo, lo, uu, W, H)


def coarse_floor(geo, lo, uu, W, H):
    """Floor mask at the layer's own resolution. Label centres and part
    neighbours (worldmap.lua) come from this, so they stay put whatever the
    drawing looks like."""
    m = Image.new('L', (W, H), 0)
    d = ImageDraw.Draw(m)
    for quad, _ in geo['floor']:
        d.polygon([tuple(p) for p in (quad - lo) / uu], fill=255)
    floor = ndimage.binary_fill_holes(ndimage.binary_closing(np.asarray(m) > 0, iterations=2))
    return ndimage.binary_opening(floor, iterations=1)


PART_MATCH = 0.5   # box overlap (intersection over union) to keep an old part's name
PART_WAS = 0.5     # a part inherits a gone part's name: box overlap, as a share of the box taken in / split off


def stable_part_names(parts, lua_path):
    """Numbers for the parts (Facility#n) and the old part names each replaces.
    Players' visited.lua stores part names, so a part keeps the number of the
    old part (in the existing worldmap.lua) whose box it overlaps most; other
    parts get unused numbers. A part that took over (some of) an old part with
    another name lists that name in 'was', so a visit there still reveals it."""
    old, uu = {}, 20.0
    if os.path.exists(lua_path):
        text = open(lua_path).read()
        m = re.search(r'uu = ([\d.]+)', text)
        uu = float(m[1]) if m else uu
        pat = r'level = "Facility#(\d+)".*?u0 = ([-\d.]+), v0 = ([-\d.]+), w = (\d+), h = (\d+)([^\n]*)'
        for m in re.finditer(pat, text):
            u0, v0 = float(m[2]), float(m[3])
            was = re.search(r'was = \{([^}]*)\}', m[6])
            old[int(m[1])] = ((u0, v0, u0 + int(m[4]) * uu, v0 + int(m[5]) * uu),
                              re.findall(r'"([^"]+)"', was[1]) if was else [])
    boxes = []
    for p in parts:
        q = np.concatenate([f[0] for f in p['floor']])
        boxes.append((*(q.min(0) - 400), *(q.max(0) + 400)))   # as render_layer

    def area(a):
        return (a[2] - a[0]) * (a[3] - a[1])

    def inter(a, b):
        iw = min(a[2], b[2]) - max(a[0], b[0])
        ih = min(a[3], b[3]) - max(a[1], b[1])
        return iw * ih if iw > 0 and ih > 0 else 0.0
    pairs = sorted(((inter(b, ob) / (area(b) + area(ob) - inter(b, ob)), i, k)
                    for i, b in enumerate(boxes) for k, (ob, _) in old.items()), reverse=True)
    num, used = [None] * len(parts), set()
    for o, i, k in pairs:
        if o >= PART_MATCH and num[i] is None and k not in used:
            num[i] = k
            used.add(k)
    nxt = max(old, default=0) + 1
    for i in range(len(parts)):
        if num[i] is None:
            num[i], nxt = nxt, nxt + 1
    was = []
    for i, b in enumerate(boxes):
        names = set(old[num[i]][1]) if num[i] in old else set()
        for k, (ob, kwas) in old.items():
            # only names that are gone: a part took in the old one, or a new
            # part split off from it
            if k in used:
                continue
            o = inter(b, ob)
            if o >= PART_WAS * area(ob) or (num[i] not in old and o >= PART_WAS * area(b)):
                names.add('Facility#%d' % k)
                names.update(kwas)
        names.discard('Facility#%d' % num[i])
        was.append(sorted(names, key=lambda n: int(n.split('#')[1])))
    return num, was


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--meshes', required=True)
    ap.add_argument('--bounds', required=True)
    ap.add_argument('--levels', required=True)
    ap.add_argument('--out', required=True, help='folder for the layer PNGs')
    ap.add_argument('--lua', help='worldmap.lua path (default <out>/../Scripts/worldmap.lua)')
    ap.add_argument('--uu', type=float, default=20.0, help='world units per pixel')
    ap.add_argument('--preview', help='also write all layers composited into one PNG')
    args = ap.parse_args()
    geo = classify(args.meshes, load_bounds(args.bounds), load_level_transforms(args.levels))
    os.makedirs(args.out, exist_ok=True)
    lua_path = args.lua or os.path.join(args.out, '..', 'Scripts', 'worldmap.lua')
    layers, centroids, masks = [], {}, {}
    items, part_was = [], {}
    for lv, g in sorted(geo.items()):
        if lv == 'Facility':
            parts = split_parts(g, args.uu)
            num, was = stable_part_names(parts, lua_path)
            for k, w, part in sorted(zip(num, was, parts), key=lambda kp: kp[0]):
                items.append(('Facility#%d' % k, 'Facility_part%02d' % k, part))
                part_was['Facility#%d' % k] = w
        else:
            items.append((lv, lv, g))
    for lv, fname, g in items:
        row = row_for(lv)
        img, lo, (W, H), floor = render_layer(g, args.uu, ROW_HUE.get(row))
        save_layer_png(img, os.path.join(args.out, fname + '.png'))   # palette PNG: decodes ~5x faster in game
        z = np.array([f[1] for f in g['floor']])
        zlo, zhi = np.percentile(z, 5), np.percentile(z, 95)
        jj, ii = np.nonzero(floor.T)
        if row:
            c = centroids.setdefault(row, [0.0, 0.0, 0])
            c[0] += (lo[0] + (jj.mean() + 0.5) * args.uu) * len(jj)
            c[1] += (lo[1] + (ii.mean() + 0.5) * args.uu) * len(jj)
            c[2] += len(jj)
        layers.append((lv, row, lo, W, H, zlo, zhi, fname))
        masks[lv] = (floor, lo)
        print('%-26s %-14s %5d x %-5d z %6.0f..%6.0f' % (lv, row or '-', W, H, zlo, zhi), file=sys.stderr)
    keep = {fname + '.png' for _, fname, _ in items}
    for f in glob.glob(os.path.join(args.out, 'Facility_part*.png')):
        if os.path.basename(f) not in keep:
            os.remove(f)   # a part that is gone (its number is not reused)
    near = near_levels(layers, masks, args.uu)
    out = ['-- Generated by tools/render_world_map.py from level geometry. Do not edit.',
           '-- Map frame: u = -Y, v = X (world units); a layer covers',
           '-- u0 .. u0 + w * uu, v0 .. v0 + h * uu.',
           'return {',
           '    uu = %g,' % args.uu,
           '    layers = {']
    for lv, row, lo, W, H, zlo, zhi, fname in layers:
        extra = ''
        if lv in near:
            extra = ', part = true, near = { %s }' % ', '.join('"%s"' % n for n in near[lv])
        if part_was.get(lv):
            extra += ', was = { %s }' % ', '.join('"%s"' % n for n in part_was[lv])
        out.append('        { level = "%s", row = %s, file = "%s.png", u0 = %.1f, v0 = %.1f, w = %d, h = %d, zmin = %.0f, zmax = %.0f%s },'
                   % (lv, ('"%s"' % row) if row else 'nil', fname, lo[0], lo[1], W, H, zlo, zhi, extra))
    out.append('    },')
    out.append('    labels = {')
    for row, (su, sv, n) in sorted(centroids.items()):
        out.append('        { row = "%s", u = %.0f, v = %.0f },' % (row, su / n, sv / n))
    out.append('    },')
    out.append('}')
    with open(lua_path, 'w') as fh:
        fh.write('\n'.join(out) + '\n')
    if args.preview:
        pu = min(l[2][0] for l in layers)
        pv = min(l[2][1] for l in layers)
        PW = int(max(l[2][0] + l[3] * args.uu for l in layers) - pu) // int(args.uu) + 1
        PH = int(max(l[2][1] + l[4] * args.uu for l in layers) - pv) // int(args.uu) + 1
        canvas = Image.new('RGBA', (PW, PH), (16, 19, 22, 255))
        for lv, row, lo, W, H, zlo, zhi, fname in sorted(layers, key=lambda l: l[5]):
            im = Image.open(os.path.join(args.out, fname + '.png')).convert('RGBA')   # palette PNG
            canvas.alpha_composite(im, (int((lo[0] - pu) / args.uu), int((lo[1] - pv) / args.uu)))
        canvas.save(args.preview)


if __name__ == '__main__':
    main()
