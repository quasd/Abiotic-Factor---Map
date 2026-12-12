"""Tram track and stations of the persistent level (.umap from retoc to-legacy).

    python3 tools/tram_lines.py Mappings.usmap Facility.umap > tram.tsv
    python3 tools/tram_lines.py Mappings.usmap Facility.umap --lua mod/AbioticMap/Scripts/tramlines.lua

TSV rows:
    rail <i> <x> <y> <z>     one sampled point of track spline i (world cm)
    station <x> <y> <z>      a TramSystem_Station actor's root location

--lua writes the facility map's tram overlay instead: polylines and stations in
the map frame (u = -Y, v = X), simplified to ~1 m, without lift shafts
(vertical rails) and with stacked stations merged.

Track splines are the SplineComponents owned by TramSystem_Rail actors. The
blueprint makes them absolute (a template default, so the cooked instance does
not store it): their points are in world space after the component's own
location and rotation. Segments are sampled as cubic Hermite curves (UE's
FInterpCurve with arrive/leave tangents) every ~2 m.
"""
import math
import sys

from level_points import rot_axes, compose
from ue_unversioned import Usmap, Package, Props, R

RAIL_OWNER = 'TramSystem_Rail_C'
STATION_OWNER = 'TramSystem_Station_C'
STEP = 200.0   # cm between samples


def read_level(usmap, path):
    pkg = Package(path)
    props = Props(usmap, pkg)
    comps, kinds = {}, {}
    for i, e in enumerate(pkg.exports):
        cls = pkg.class_name(e)
        kinds[i + 1] = (cls, e['outer'])
        try:
            d = props.read_props(R(pkg.data, e['off'] + 4), cls)
        except Exception:
            continue
        comps[i + 1] = d
    return pkg, comps, kinds


def local(d):
    loc = d.get('RelativeLocation', (0.0, 0.0, 0.0))
    rot = d.get('RelativeRotation', (0.0, 0.0, 0.0))
    sc = d.get('RelativeScale3D', (1.0, 1.0, 1.0))
    if not isinstance(sc, tuple):
        sc = (1.0, 1.0, 1.0)
    ax = rot_axes(*rot)
    return list(loc), [[v * sc[k] for v in ax[k]] for k in range(3)]


def world(comps, idx, depth=0):
    d = comps.get(idx, {})
    tr = local(d)
    parent = d.get('AttachParent')
    if isinstance(parent, str):
        parent = int(parent) if parent.lstrip('-').isdigit() else None
    if parent and parent in comps and depth < 64:
        tr = compose(tr, world(comps, parent, depth + 1))
    return tr


def apply(tr, p):
    t, a = tr
    return [t[j] + p[0] * a[0][j] + p[1] * a[1][j] + p[2] * a[2][j] for j in range(3)]


def hermite(p0, m0, p1, m1, s):
    s2, s3 = s * s, s * s * s
    h00, h10, h01, h11 = 2 * s3 - 3 * s2 + 1, s3 - 2 * s2 + s, -2 * s3 + 3 * s2, s3 - s2
    return [h00 * p0[k] + h10 * m0[k] + h01 * p1[k] + h11 * m1[k] for k in range(3)]


def sample(points, closed=False):
    """points: dicts with OutVal, ArriveTangent, LeaveTangent, InterpMode (local)."""
    def g(p, key):
        v = p.get(key, (0.0, 0.0, 0.0))
        return list(v) if isinstance(v, tuple) else [0.0, 0.0, 0.0]
    pts = [(g(p, 'OutVal'), g(p, 'ArriveTangent'), g(p, 'LeaveTangent'), int(p.get('InterpMode', 1))) for p in points]
    if closed and len(pts) > 1:
        pts.append(pts[0])
    out = [pts[0][0]] if pts else []
    for (p0, _, l0, mode), (p1, a1, _, _) in zip(pts, pts[1:]):
        dist = math.dist(p0, p1)
        n = max(1, int(dist / STEP))
        for k in range(1, n + 1):
            s = k / n
            if mode == 0:   # linear
                out.append([p0[j] + (p1[j] - p0[j]) * s for j in range(3)])
            elif mode == 5:  # constant
                out.append(p0 if k < n else p1)
            else:
                out.append(hermite(p0, l0, p1, a1, s))
    return out


def tram(usmap, path):
    pkg, comps, kinds = read_level(usmap, path)
    rails, stations = [], []
    for idx, (cls, outer) in kinds.items():
        owner = kinds.get(outer, ('', 0))[0]
        d = comps.get(idx)
        if d is None:
            continue
        if cls == 'SplineComponent' and owner == RAIL_OWNER:
            curves = d.get('SplineCurves') or {}
            pts = (curves.get('position') or curves.get('Position') or {}).get('Points') or []
            if len(pts) < 2:
                continue
            # The rail blueprint's spline is absolute (template default, so not
            # stored); an instance that turns that off is relative to its parent.
            tr = world(comps, idx) if d.get('bAbsoluteLocation') is False else local(d)
            closed = bool(d.get('bClosedLoop'))
            rails.append([apply(tr, p) for p in sample(pts, closed)])
        elif owner == STATION_OWNER and 'RelativeLocation' in d and not d.get('AttachParent'):
            stations.append(apply(world(comps, idx), (0.0, 0.0, 0.0)))
    return rails, stations


def simplify(pts, tol):
    """Douglas-Peucker on 2D points."""
    if len(pts) < 3:
        return pts
    (ax, ay), (bx, by) = pts[0], pts[-1]
    dx, dy = bx - ax, by - ay
    n = math.hypot(dx, dy)
    best, bi = -1.0, 0
    for i in range(1, len(pts) - 1):
        px, py = pts[i]
        d = abs(dy * (px - ax) - dx * (py - ay)) / n if n > 1e-9 else math.hypot(px - ax, py - ay)
        if d > best:
            best, bi = d, i
    if best <= tol:
        return [pts[0], pts[-1]]
    return simplify(pts[:bi + 1], tol)[:-1] + simplify(pts[bi:], tol)


def write_lua(rails, stations, path, tol=100.0):
    lines = []
    for line in rails:
        uv = [(-p[1], p[0]) for p in line]
        us, vs = [q[0] for q in uv], [q[1] for q in uv]
        if max(max(us) - min(us), max(vs) - min(vs)) < 500:   # lift shaft
            continue
        lines.append(simplify(uv, tol))
    merged = []
    for p in stations:
        u, v = -p[1], p[0]
        if all(math.hypot(u - a, v - b) > 300 for a, b in merged):
            merged.append((u, v))
    with open(path, 'w') as f:
        f.write('-- Generated by tools/tram_lines.py from the persistent level. Do not edit.\n')
        f.write('-- Tram track polylines {u1, v1, u2, v2, ...} and stations {u, v}, map frame.\n')
        f.write('return {\n    lines = {\n')
        for l in lines:
            f.write('        { ' + ', '.join('%.0f, %.0f' % q for q in l) + ' },\n')
        f.write('    },\n    stations = {\n')
        for u, v in merged:
            f.write('        { %.0f, %.0f },\n' % (u, v))
        f.write('    },\n}\n')
    return lines, merged


if __name__ == '__main__':
    rails, stations = tram(Usmap(sys.argv[1]), sys.argv[2])
    if len(sys.argv) > 4 and sys.argv[3] == '--lua':
        lines, merged = write_lua(rails, stations, sys.argv[4])
        print('%d lines, %d segments, %d stations -> %s' % (len(lines), sum(len(l) - 1 for l in lines),
              len(merged), sys.argv[4]), file=sys.stderr)
        sys.exit(0)
    for i, line in enumerate(rails):
        for p in line:
            print('rail\t%d\t%.1f\t%.1f\t%.1f' % (i, *p))
    for p in stations:
        print('station\t%.1f\t%.1f\t%.1f' % tuple(p))
    print('%d rails, %d points, %d stations' % (len(rails), sum(map(len, rails)), len(stations)), file=sys.stderr)
