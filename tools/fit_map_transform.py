"""Fit world -> map-texture similarity transforms by registering level geometry
against the paper map artwork.

    python3 tools/fit_map_transform.py --points DIR --textures DIR [--debug DIR]

DIR for points holds <Level>.tsv files from tools/level_points.py; textures
holds the exported map PNGs (1024x512). Prints a calibration_defaults.lua body.

Method: the map's floor plan (coloured, non-grey pixels, largest connected
parts, holes filled) is a binary mask M. Mesh positions of the row's levels are
rasterised, rotated and scaled; for each (angle, scale) the translation that
maximises sum(occupied * (2M - 1)) comes from an FFT cross-correlation. Coarse
search over all angles, then a fine search around the best result.
"""
import argparse
import math
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

# row -> (texture, sublevels, options). 'north': expected angle from the map's
# north arrow (arrow direction + 90, as the level geometry shows for the
# upright Office and Dam maps); the search stays within +-30 deg of it. The arrow tip is the vertex opposite the N label.
# Sublevels: only the ones the map draws (MF Mines/Maggot are "unmapped",
# Labs_* and Containment share Labs' frame or would add floors drawn elsewhere,
# the Reservoir lake is not drawn). The fitted transform is in world space, so
# it still applies to every sublevel of the row.
# Mask options: mode 'colour': coloured plan on a
# grey page (saturation); mode 'background': anything unlike the page colour.
ROWS = {
    'Map_Office1': ('T_Office1_Map', ['Office1'], {'north': 90, 'mode': 'colour'}),
    'Map_Office2': ('T_Office2_Map', ['Office2'], {'north': 90, 'mode': 'colour'}),
    'Map_Office3': ('T_Office3_Map', ['Office3'], {'north': 90, 'mode': 'colour'}),
    'Map_MF': ('Map_MF', ['MFWest', 'MFHQ', 'MFFoundry'], {'north': 240, 'mode': 'background'}),
    'Map_Pens': ('Map_Pens', ['Pens'], {'north': 345, 'mode': 'colour'}),
    'Map_Lab': ('Map_Labs', ['Labs'], {'north': 30, 'mode': 'background'}),
    'Map_Security': ('Map_Security', ['Security'], {'north': 350, 'mode': 'background'}),
    'Map_Dam': ('Map_Dam', ['Dam', 'Dam_Central', 'Dam_Hydroplant', 'Dam_Lower', 'Dam_Waterfall'],
                {'north': 90, 'mode': 'background', 'roi': (0, 0, 500, 512)}),
    'Map_Reactors': ('Map_Reactor', ['Plant'], {'north': 240, 'mode': 'background'}),
    # The Residences map is a washed-out sketch with no north arrow: no reliable fit.
    'Map_Residence': ('Map_ResidenceTerribleMap', ['Residence'], {'mode': 'background', 'skip': True}),
}


def plan_mask(png, mode='background', roi=None, frame=14, keep=0.15, tol=0.12):
    """Floor-plan mask of a paper map: pixels that differ from the background
    colour (the most common colour inside the frame), largest connected parts
    only (labels and title letters are small and dropped), holes filled.
    roi = (x0, y0, x1, y1) limits the search to the drawn map area."""
    img = np.asarray(Image.open(png).convert('RGB')).astype(float) / 255
    h, w, _ = img.shape
    x0, y0, x1, y1 = roi or (0, 0, w, h)
    x0, y0, x1, y1 = max(x0, frame), max(y0, frame), min(x1, w - frame), min(y1, h - frame)
    inner = img[y0:y1, x0:x1]
    q = np.round(inner * 15).astype(int)
    key = q[..., 0] * 256 + q[..., 1] * 16 + q[..., 2]
    vals, counts = np.unique(key, return_counts=True)
    k = vals[np.argmax(counts)]
    bg = np.array([k // 256, (k // 16) % 16, k % 16]) / 15
    if mode == 'colour':
        mx, mn = inner.max(2), inner.min(2)
        sub = ((mx - mn) / np.maximum(mx, 1e-6) > 0.25) | (mx < 0.45)
    else:
        sub = np.abs(inner - bg).max(2) > tol
    m = np.zeros((h, w), bool)
    m[y0:y1, x0:x1] = sub
    m = ndimage.binary_opening(m, iterations=1)
    m = ndimage.binary_closing(m, iterations=3)
    lab, n = ndimage.label(m, structure=np.ones((3, 3)))
    if n == 0:
        return m
    area = ndimage.sum(m, lab, range(1, n + 1))
    big = [i + 1 for i, a in enumerate(area) if a >= keep * area.max()]
    m = np.isin(lab, big)
    return ndimage.binary_fill_holes(m)


def load_bounds(path):
    out = {}
    for line in open(path):
        f = line.rstrip('\n').split('\t')
        out[f[0]] = (np.array(f[1:4], float), np.array(f[4:7], float))
    return out


def load_level_transforms(path):
    """level name -> 3x3 rotation matrix (rows = rotated unit axes) and translation."""
    out = {}
    for line in open(path):
        f = line.split()
        t = np.array(f[1:4], float)
        x, y, z, w = map(float, f[4:8])
        rot = np.array([
            [1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)],
            [2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)],
            [2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)],
        ])
        out[f[0]] = (rot, t)
    return out


def load_boxes(dirname, levels, bounds, level_tf, max_size=4000.0, flat=True):
    """World XY outlines (8 projected corners, complex) of every placed mesh's
    bounding box, in running-world coordinates (sublevel LevelTransform applied).
    Boxes larger than max_size uu across (terrain, sky, cliffs) are dropped.
    With flat, only slabs are kept (floors, ceilings: height < 1/4 of the
    smaller horizontal side, at least 100 uu across), which trace walkable area
    much like the paper maps do, without exterior shells and rock."""
    polys = []
    for lv in levels:
        name = 'Facility_%s' % lv
        f = os.path.join(dirname, name + '.tsv')
        if not os.path.exists(f):
            continue
        lrot, lt = level_tf.get(name, (np.eye(3), np.zeros(3)))
        for line in open(f):
            r = line.rstrip('\n').split('\t')
            b = bounds.get(r[0])
            if b is None:
                continue
            t = np.array(r[1:4], float)
            ax = np.array(r[4:13], float).reshape(3, 3)
            o, e = b
            c = []
            for sx in (-1, 1):
                for sy in (-1, 1):
                    for sz in (-1, 1):
                        p = o + e * (sx, sy, sz)
                        c.append(t + p @ ax)
            c = np.array(c) @ lrot + lt
            if flat:
                lx = np.linalg.norm(ax[0]) * e[0]
                ly = np.linalg.norm(ax[1]) * e[1]
                lz = np.linalg.norm(ax[2]) * e[2]
                ext = sorted((lx, ly, lz))
                vert = abs(ax[2][2]) / max(np.linalg.norm(ax[2]), 1e-9)
                # thinnest local axis must point up (slab lying flat)
                thin = int(np.argmin((lx, ly, lz)))
                up = abs(ax[thin][2]) / max(np.linalg.norm(ax[thin]), 1e-9)
                if not (ext[0] < 0.25 * ext[1] and ext[1] >= 50 and up > 0.9):
                    continue
            xy = c[:, 0] + 1j * c[:, 1]
            if np.ptp(xy.real) > max_size or np.ptp(xy.imag) > max_size:
                continue
            polys.append(xy)
    return polys


def footprint(polys, cell=25.0):
    """Filled top-down silhouette: union of mesh boxes, holes filled.
    Returns complex world positions of the occupied cell centres."""
    from PIL import ImageDraw
    allp = np.concatenate(polys)
    lo = complex(allp.real.min() - 4 * cell, allp.imag.min() - 4 * cell)
    w = int(np.ptp(allp.real) / cell) + 8
    h = int(np.ptp(allp.imag) / cell) + 8
    img = Image.new('1', (w, h), 0)
    dr = ImageDraw.Draw(img)
    for xy in polys:
        q = (xy - lo) / cell
        hull = convex_hull(list(zip(q.real, q.imag)))
        dr.polygon(hull, fill=1)
    g = np.asarray(img, bool)
    g = ndimage.binary_fill_holes(ndimage.binary_closing(g, iterations=2))
    jj, ii = np.nonzero(g.T)
    return lo + (jj + 0.5) * cell + 1j * (ii + 0.5) * cell


def convex_hull(pts):
    pts = sorted(set(pts))
    if len(pts) <= 2:
        return pts

    def half(seq):
        h = []
        for p in seq:
            while len(h) >= 2 and ((h[-1][0] - h[-2][0]) * (p[1] - h[-2][1])
                                   - (h[-1][1] - h[-2][1]) * (p[0] - h[-2][0])) <= 0:
                h.pop()
            h.append(p)
        return h
    lower, upper = half(pts), half(reversed(pts))
    return lower[:-1] + upper[:-1]


def raster(z, shape, dil):
    """z: complex positions in texture pixels -> binary occupancy."""
    h, w = shape
    u, v = np.round(z.real).astype(int), np.round(z.imag).astype(int)
    ok = (u >= 0) & (u < w) & (v >= 0) & (v < h)
    occ = np.zeros(shape, bool)
    occ[v[ok], u[ok]] = True
    if dil:
        occ = ndimage.binary_dilation(occ, iterations=dil)
    return occ, ok.mean()


def best_shift(occ, F):
    """argmax over translations of sum(occ shifted * kernel), via FFT."""
    c = np.fft.irfft2(F * np.conj(np.fft.rfft2(occ)), s=occ.shape)
    i = np.argmax(c)
    return c.flat[i], np.unravel_index(i, c.shape)


def fit(zw, mask, pad=1.0, cell=25.0, angle=None, span=30):
    full = mask
    zc = np.median(zw)
    zw = zw - zc

    def setup(m):
        h, w = m.shape
        H, W = int(h * (1 + pad)), int(w * (1 + pad))
        ker = np.full((H, W), -1.0)
        ker[:h, :w] = np.where(m, 1.0, -1.0)
        return (H, W), np.fft.rfft2(ker)

    ext = math.sqrt(len(zw) * cell * cell / math.pi)
    s0 = math.sqrt(mask.sum() / math.pi) / ext

    def score(ang, s, shape, F, f=1.0):
        H, W = shape
        a = s * f * np.exp(1j * math.radians(ang))
        off = complex(W / 2, H / 2)
        occ, _ = raster(a * zw + off, (H, W), max(0, int(math.ceil(cell * s * f / 2 - 0.5))))
        val, (dy, dx) = best_shift(occ, F)
        b = off + complex(dx if dx < W / 2 else dx - W, dy if dy < H / 2 else dy - H)
        return val, a / f, b / f

    # coarse: half resolution, all angles
    half = ndimage.zoom(mask.astype(float), 0.5, order=1) > 0.5
    shp, F = setup(half)
    best = None
    angles = range(0, 360, 2) if angle is None else range(int(angle - span), int(angle + span) + 1, 2)
    for ang in angles:
        for k in np.arange(-0.5, 0.51, 0.05):
            r = score(ang, s0 * math.exp(k), shp, F, 0.5)
            if best is None or r[0] > best[0][0]:
                best = (r, ang, s0 * math.exp(k))
    shp, F = setup(full)
    for span_a, step_a, span_k, step_k in ((3, 0.5, 0.06, 0.01), (0.6, 0.1, 0.012, 0.002)):
        cand = best
        ang0, s_0 = best[1], best[2]
        for da in np.arange(-span_a, span_a + 1e-9, step_a):
            for dk in np.arange(-span_k, span_k + 1e-9, step_k):
                r = score(ang0 + da, s_0 * math.exp(dk), shp, F)
                if r[0] > cand[0][0]:
                    cand = (r, ang0 + da, s_0 * math.exp(dk))
        best = cand
    (_, a, b), ang, s = best
    occ, inside = raster(a * zw + b, mask.shape, max(0, int(math.ceil(cell * s / 2 - 0.5))))
    iou = (occ & mask).sum() / max((occ | mask).sum(), 1)
    return {'a': a, 'b': b - a * zc, 'angle': ang % 360, 'scale': s, 'iou': iou,
            'precision': (occ & mask).sum() / max(occ.sum(), 1),
            'recall': (occ & mask).sum() / max(mask.sum(), 1), 'inside': inside}


def debug_png(path, png, mask, zw, t):
    img = np.asarray(Image.open(png).convert('RGB')).copy()
    occ, _ = raster(t['a'] * zw + t['b'], mask.shape, 1)
    edge = mask ^ ndimage.binary_erosion(mask)
    img[occ] = (img[occ] * 0.5 + np.array([255, 0, 0]) * 0.5).astype(np.uint8)
    img[edge] = (0, 0, 255)
    Image.fromarray(img).save(path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--meshes', required=True, help='folder of <Level>.tsv from level_points.py')
    ap.add_argument('--bounds', required=True, help='mesh_bounds.py output')
    ap.add_argument('--levels', required=True, help='level_transforms.py output')
    ap.add_argument('--extra', nargs='*', default=[], help='ROW=Level to add levels to a row')
    ap.add_argument('--textures', required=True)
    ap.add_argument('--debug')
    ap.add_argument('--rows', nargs='*')
    ap.add_argument('--only', nargs='*', default=[], help='ROW=Level,Level to replace a row\'s levels')
    ap.add_argument('--tag', default='')
    args = ap.parse_args()
    bounds = load_bounds(args.bounds)
    level_tf = load_level_transforms(args.levels)
    for e in args.only:
        r, lv = e.split('=')
        ROWS[r] = (ROWS[r][0], lv.split(','), ROWS[r][2])
    for e in args.extra:
        r, lv = e.split('=')
        ROWS[r] = (ROWS[r][0], ROWS[r][1] + [lv], ROWS[r][2])
    out = ['return {']
    for row, (tex, levels, opts) in ROWS.items():
        if args.rows and row not in args.rows:
            continue
        if opts.get('skip') and not args.rows:
            continue
        png = os.path.join(args.textures, tex + '.png')
        mopts = {k: v for k, v in opts.items() if k in ('mode', 'roi')}
        mask = plan_mask(png, **mopts)
        polys = load_boxes(args.meshes, levels, bounds, level_tf)
        zw = footprint(polys)
        t = fit(zw, mask, angle=opts.get('north'))
        print('%-14s angle %7.2f  scale %.5f px/uu  IoU %.3f  precision %.3f  recall %.3f  meshes %d'
              % (row, t['angle'], t['scale'], t['iou'], t['precision'], t['recall'], len(polys)), file=sys.stderr)
        if args.debug:
            debug_png(os.path.join(args.debug, row + args.tag + '.png'), png, mask, zw, t)
        # three world anchors spanning the footprint -> exact similarity for Calib.Solve
        lo = (np.percentile(zw.real, 10), np.percentile(zw.imag, 10))
        hi = (np.percentile(zw.real, 90), np.percentile(zw.imag, 90))
        out.append('    -- %s: auto-fit, angle %.2f deg, %.4f px/uu, IoU %.2f'
                   % (row, t['angle'], t['scale'], t['iou']))
        out.append('    ["%s"] = {' % row)
        for x, y in ((lo[0], lo[1]), (hi[0], lo[1]), (lo[0], hi[1])):
            wv = t['a'] * complex(x, y) + t['b']
            out.append('        { x = %.1f, y = %.1f, u = %.1f, v = %.1f },' % (x, y, wv.real, wv.imag))
        out.append('    },')
    out.append('}')
    print('\n'.join(out))


if __name__ == '__main__':
    main()
