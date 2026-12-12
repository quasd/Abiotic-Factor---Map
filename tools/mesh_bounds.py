"""Local bounding boxes of StaticMesh assets (retoc to-legacy output).

    python3 tools/mesh_bounds.py Mappings.usmap ROOT < mesh_paths > bounds.tsv

ROOT is the extraction folder holding AbioticFactor/Content/... and Engine/...
Each row: mesh path, origin xyz, extent xyz (from UStaticMesh::ExtendedBounds).
"""
import os
import sys

from ue_unversioned import Usmap, Package, Props, R


def asset_file(root, path):
    pkg = path.split('.')[0]
    if pkg.startswith('/Game/'):
        rel = 'AbioticFactor/Content/' + pkg[6:]
    elif pkg.startswith('/Engine/'):
        rel = 'Engine/Content/' + pkg[8:]
    else:
        return None
    return os.path.join(root, rel + '.uasset')


def bounds(usmap, file):
    pkg = Package(file)
    props = Props(usmap, pkg)
    for e in pkg.exports:
        if pkg.class_name(e) == 'StaticMesh':
            d = props.read_props(R(pkg.data, e['off'] + 4), 'StaticMesh', wanted=['ExtendedBounds'])
            b = d.get('ExtendedBounds')
            if b:
                return b.get('Origin', (0, 0, 0)), b.get('BoxExtent', (0, 0, 0))
    return None


if __name__ == '__main__':
    u = Usmap(sys.argv[1])
    for line in sys.stdin:
        path = line.strip()
        f = asset_file(sys.argv[2], path)
        if not f or not os.path.exists(f):
            continue
        try:
            b = bounds(u, f)
        except Exception as ex:
            print('skip %s: %s' % (path, ex), file=sys.stderr)
            continue
        if b:
            print('\t'.join([path] + ['%.2f' % v for v in b[0] + b[1]]))
