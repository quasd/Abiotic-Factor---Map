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

Writes <out>/<Level>.png and <out>/../Scripts/worldmap.lua (layer placement,
height range, sector row, label anchor per row).
"""
import argparse
import colorsys
import glob
import os
import sys

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fit_map_transform import load_bounds, load_level_transforms  # noqa: E402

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


def row_for(level):
    for prefix, row in LEVEL_TO_ROW:
        if level.startswith(prefix):
            return row
    return None


def classify(meshdir, bounds, level_tf):
    """level -> {'floor': [(quad, ztop)], 'wall': [quad]} in map coordinates
    (u = -Y, v = X); quads are 4x2 arrays (bottom face of the box)."""
    out = {}
    for f in sorted(glob.glob(os.path.join(meshdir, 'Facility_*.tsv'))):
        lv = os.path.basename(f)[:-4]
        lrot, lt = level_tf.get(lv, (np.eye(3), np.zeros(3)))
        floors, walls = [], []
        for line in open(f):
            r = line.rstrip('\n').split('\t')
            b = bounds.get(r[0])
            if b is None:
                continue
            t = np.array(r[1:4], float)
            ax = np.array(r[4:13], float).reshape(3, 3)
            o, e = b
            ext = [np.linalg.norm(ax[i]) * e[i] for i in range(3)]
            if max(ext) * 2 > MAX_MESH:
                continue
            c = np.array([t + (o + e * (sx, sy, sz)) @ ax
                          for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]) @ lrot + lt
            s = sorted(ext)
            thin = int(np.argmin(ext))
            up = abs((ax[thin] @ lrot)[2]) / max(np.linalg.norm(ax[thin]), 1e-9)
            quad = c[[0, 2, 6, 4]][:, :2]
            quad = np.stack([-quad[:, 1], quad[:, 0]], 1)
            if s[0] < 0.25 * s[1] and s[1] >= 50 and up > 0.9:
                floors.append((quad, c[:, 2].max()))
            elif up < 0.2 and s[0] < 60 and np.ptp(c[:, 2]) >= WALL_MIN_H and s[2] >= 100:
                walls.append((quad, c[:, 2].min(), c[:, 2].max()))
        if floors:
            out[lv] = {'floor': floors, 'wall': walls}
    return out


def render_layer(geo, uu, hue):
    q = np.concatenate([f[0] for f in geo['floor']])
    lo = np.percentile(q, 0.5, axis=0) - 400
    hi = np.percentile(q, 99.5, axis=0) + 400
    W, H = np.ceil((hi - lo) / uu).astype(int)

    def P(quad):
        return [tuple(p) for p in (quad - lo) / uu]

    m = Image.new('L', (W, H), 0)
    d = ImageDraw.Draw(m)
    for quad, _ in geo['floor']:
        d.polygon(P(quad), fill=255)
    floor = np.asarray(m) > 0
    floor = ndimage.binary_fill_holes(ndimage.binary_closing(floor, iterations=2))
    floor = ndimage.binary_opening(floor, iterations=1)
    wm = Image.new('L', (W, H), 0)
    d = ImageDraw.Draw(wm)
    for quad, _, _ in geo['wall']:
        d.polygon(P(quad), fill=255, outline=255)
    walls = (np.asarray(wm) > 0) & ndimage.binary_dilation(floor, iterations=1)
    rim = floor & ~ndimage.binary_erosion(floor, iterations=2)

    rgba = np.zeros((H, W, 4))
    halo = ndimage.gaussian_filter((ndimage.binary_dilation(floor, iterations=3)).astype(float), 2.0)
    rgba[..., 3] = np.clip(halo * 0.75, 0, 1) * 255          # dark halo (rgb 0)
    if hue is None:
        fc = np.array([62, 70, 74])
        rc = np.array([150, 160, 165])
    else:
        fc = np.array(colorsys.hsv_to_rgb(hue, 0.32, 0.36)) * 255
        rc = np.array(colorsys.hsv_to_rgb(hue, 0.30, 0.72)) * 255
    rgba[floor, :3] = fc
    rgba[floor, 3] = 255
    rgba[walls, :3] = (214, 224, 228)
    rgba[walls, 3] = 255
    rgba[rim, :3] = rc
    rgba[rim, 3] = 255
    return Image.fromarray(rgba.astype(np.uint8), 'RGBA'), lo, (W, H), floor


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--meshes', required=True)
    ap.add_argument('--bounds', required=True)
    ap.add_argument('--levels', required=True)
    ap.add_argument('--out', required=True, help='folder for the layer PNGs')
    ap.add_argument('--lua', help='worldmap.lua path (default <out>/../Scripts/worldmap.lua)')
    ap.add_argument('--uu', type=float, default=16.0, help='world units per pixel')
    ap.add_argument('--preview', help='also write all layers composited into one PNG')
    args = ap.parse_args()
    geo = classify(args.meshes, load_bounds(args.bounds), load_level_transforms(args.levels))
    os.makedirs(args.out, exist_ok=True)
    lua_path = args.lua or os.path.join(args.out, '..', 'Scripts', 'worldmap.lua')
    layers, centroids = [], {}
    for lv, g in sorted(geo.items()):
        row = row_for(lv)
        img, lo, (W, H), floor = render_layer(g, args.uu, ROW_HUE.get(row))
        img.save(os.path.join(args.out, lv + '.png'), optimize=True)
        z = np.array([f[1] for f in g['floor']])
        zlo, zhi = np.percentile(z, 5), np.percentile(z, 95)
        jj, ii = np.nonzero(floor.T)
        if row:
            c = centroids.setdefault(row, [0.0, 0.0, 0])
            c[0] += (lo[0] + (jj.mean() + 0.5) * args.uu) * len(jj)
            c[1] += (lo[1] + (ii.mean() + 0.5) * args.uu) * len(jj)
            c[2] += len(jj)
        layers.append((lv, row, lo, W, H, zlo, zhi))
        print('%-26s %-14s %5d x %-5d z %6.0f..%6.0f' % (lv, row or '-', W, H, zlo, zhi), file=sys.stderr)
    out = ['-- Generated by tools/render_world_map.py from level geometry. Do not edit.',
           '-- Map frame: u = -Y, v = X (world units); a layer covers',
           '-- u0 .. u0 + w * uu, v0 .. v0 + h * uu.',
           'return {',
           '    uu = %g,' % args.uu,
           '    layers = {']
    for lv, row, lo, W, H, zlo, zhi in layers:
        out.append('        { level = "%s", row = %s, file = "%s.png", u0 = %.1f, v0 = %.1f, w = %d, h = %d, zmin = %.0f, zmax = %.0f },'
                   % (lv, ('"%s"' % row) if row else 'nil', lv, lo[0], lo[1], W, H, zlo, zhi))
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
        for lv, row, lo, W, H, zlo, zhi in sorted(layers, key=lambda l: l[5]):
            im = Image.open(os.path.join(args.out, lv + '.png'))
            canvas.alpha_composite(im, (int((lo[0] - pu) / args.uu), int((lo[1] - pv) / args.uu)))
        canvas.save(args.preview)


if __name__ == '__main__':
    main()
