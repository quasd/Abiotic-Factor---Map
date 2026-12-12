"""Placed static meshes of a cooked level (.umap from retoc to-legacy).

    python3 tools/level_points.py Mappings.usmap Level.umap [...] > meshes.tsv

One row per StaticMeshComponent: mesh package path, then the world transform as
translation (3) and the scaled local axes X, Y, Z (3 x 3), so a local point p
maps to  T + p.x * AX + p.y * AY + p.z * AZ.  Transforms are composed through
AttachParent. Instanced meshes (ISM/HISM) are not included.
"""
import math
import sys

from ue_unversioned import Usmap, Package, Props, R


def rot_axes(p, y, r):
    """UE FRotationMatrix rows (local X, Y, Z axes in parent space), degrees."""
    sp, cp = math.sin(math.radians(p)), math.cos(math.radians(p))
    sy, cy = math.sin(math.radians(y)), math.cos(math.radians(y))
    sr, cr = math.sin(math.radians(r)), math.cos(math.radians(r))
    return [
        [cp * cy, cp * sy, sp],
        [sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp],
        [-(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp],
    ]


def compose(child, parent):
    """child, parent: (T, axes). Returns child expressed in parent's parent space."""
    ct, ca = child
    pt, pa = parent
    t = [pt[j] + sum(ct[k] * pa[k][j] for k in range(3)) for j in range(3)]
    a = [[sum(ca[i][k] * pa[k][j] for k in range(3)) for j in range(3)] for i in range(3)]
    return t, a


def level_meshes(usmap, path):
    pkg = Package(path)
    props = Props(usmap, pkg)
    comps = {}
    for i, e in enumerate(pkg.exports):
        try:
            d = props.read_props(R(pkg.data, e['off'] + 4), pkg.class_name(e))
        except Exception:
            continue
        if 'RelativeLocation' in d or 'AttachParent' in d or 'StaticMesh' in d:
            comps[i + 1] = d

    def local(d):
        loc = d.get('RelativeLocation', (0.0, 0.0, 0.0))
        rot = d.get('RelativeRotation', (0.0, 0.0, 0.0))
        sc = d.get('RelativeScale3D', (1.0, 1.0, 1.0))
        if not isinstance(sc, tuple):
            sc = (1.0, 1.0, 1.0)
        ax = rot_axes(*rot)
        return list(loc), [[v * sc[k] for v in ax[k]] for k in range(3)]

    def world(idx, depth=0):
        d = comps[idx]
        tr = local(d)
        parent = d.get('AttachParent')
        if parent and parent in comps and depth < 64:
            tr = compose(tr, world(parent, depth + 1))
        return tr

    out = []
    for idx, d in comps.items():
        mesh = d.get('StaticMesh')
        if not mesh or mesh >= 0:
            continue
        t, a = world(idx)
        out.append((pkg.import_path(mesh), t, a))
    return out


if __name__ == '__main__':
    u = Usmap(sys.argv[1])
    for p in sys.argv[2:]:
        for mesh, t, a in level_meshes(u, p):
            print('\t'.join([mesh] + ['%.2f' % v for v in t] + ['%.5f' % v for row in a for v in row]))
