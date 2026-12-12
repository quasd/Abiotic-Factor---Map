"""LevelTransform of every streamed sublevel in the persistent level.

    python3 tools/level_transforms.py Mappings.usmap Facility.umap > levels.tsv

Each row: level name, translation xyz, rotation quaternion xyzw. A sublevel's
local position p is at  Translation + Rotate(Quat, p)  in the running world.
"""
import sys

from ue_unversioned import Usmap, Package, Props, R

if __name__ == '__main__':
    u = Usmap(sys.argv[1])
    pkg = Package(sys.argv[2])
    props = Props(u, pkg)
    for e in pkg.exports:
        if pkg.class_name(e) != 'LevelStreamingDynamic':
            continue
        d = props.read_props(R(pkg.data, e['off'] + 4), 'LevelStreamingDynamic')
        world = d.get('WorldAsset', '')
        name = world.split(':')[0].rsplit('.', 1)[-1]
        lt = d.get('LevelTransform', {})
        t = lt.get('Translation', (0.0, 0.0, 0.0))
        q = lt.get('Rotation', (0.0, 0.0, 0.0, 1.0))
        print('\t'.join([name] + ['%.6f' % v for v in tuple(t) + tuple(q)]))
