"""Property schemas of cooked blueprint classes, for decoding level instances.

The usmap dump only holds native classes. A blueprint class's own properties
are in its BlueprintGeneratedClass export (the ChildProperties list of FProperty
records), so register_blueprint() reads them and adds the class to the Usmap
as if it had been dumped:

    u = Usmap(...)
    register_blueprint(u, 'AbioticActor.uasset', 'Actor')
    register_blueprint(u, 'Button_Generic.uasset', 'AbioticActor_C')
    register_blueprint(u, 'Button_Keypad.uasset', 'Button_Generic_C')
    Props(u, level_pkg).read_props(r, 'Button_Keypad_C')

Blueprint user enums decode as their byte value. Blueprint user structs are
not supported (reading one raises, like any unknown type).
"""
from ue_unversioned import (Package, R, T_ARRAY, T_BOOL, T_BYTE, T_DELEGATE, T_DOUBLE, T_ENUM,
                            T_FLOAT, T_INT, T_INT8, T_INT16, T_INT64, T_MAP, T_MCDELEGATE, T_NAME,
                            T_OBJECT, T_SET, T_SOFTOBJ, T_STR, T_STRUCT, T_TEXT, T_UINT16, T_UINT32,
                            T_UINT64, T_INTERFACE, T_WEAKOBJ, T_LAZYOBJ, T_FIELDPATH)

SIMPLE = {
    'BoolProperty': (T_BOOL,), 'ByteProperty': (T_BYTE,), 'Int8Property': (T_INT8,),
    'Int16Property': (T_INT16,), 'IntProperty': (T_INT,), 'Int64Property': (T_INT64,),
    'UInt16Property': (T_UINT16,), 'UInt32Property': (T_UINT32,), 'UInt64Property': (T_UINT64,),
    'FloatProperty': (T_FLOAT,), 'DoubleProperty': (T_DOUBLE,), 'NameProperty': (T_NAME,),
    'StrProperty': (T_STR,), 'TextProperty': (T_TEXT,), 'ObjectProperty': (T_OBJECT,),
    'ClassProperty': (T_OBJECT,), 'WeakObjectProperty': (T_WEAKOBJ,),
    'LazyObjectProperty': (T_LAZYOBJ,), 'InterfaceProperty': (T_INTERFACE,),
    'SoftObjectProperty': (T_SOFTOBJ,), 'SoftClassProperty': (T_SOFTOBJ,),
    'DelegateProperty': (T_DELEGATE,), 'MulticastInlineDelegateProperty': (T_MCDELEGATE,),
    'MulticastSparseDelegateProperty': (T_MCDELEGATE,), 'MulticastDelegateProperty': (T_MCDELEGATE,),
    'FieldPathProperty': (T_FIELDPATH,),
}


class _Reader:
    def __init__(self, pkg, r):
        self.pkg, self.r = pkg, r

    def fname(self):
        i, n = self.r.i32(), self.r.i32()
        if not 0 <= i < len(self.pkg.names):
            raise ValueError('bad name index')
        s = self.pkg.names[i]
        return s if n == 0 else '%s_%d' % (s, n - 1)

    def prop(self):
        """One serialized FProperty -> (name, array dim, usmap type tuple)."""
        r = self.r
        ty = self.fname()
        if not ty.endswith('Property'):
            raise ValueError('not a property: ' + ty)
        name = self.fname()
        r.u32()                                        # object flags
        dim, _size, _pflags, _rep = r.i32(), r.i32(), r.u64(), r.u16()
        self.fname(); r.u8()                           # RepNotify func, BlueprintReplicationCondition
        if ty in ('ObjectProperty', 'WeakObjectProperty', 'SoftObjectProperty', 'LazyObjectProperty',
                  'InterfaceProperty'):
            r.i32()
        elif ty in ('ClassProperty', 'SoftClassProperty'):
            r.i32(); r.i32()
        elif ty == 'StructProperty':
            return name, dim, (T_STRUCT, self.pkg.ref_name(r.i32()))
        elif ty == 'BoolProperty':
            r.raw(6)
        elif ty == 'ByteProperty':
            r.i32()
        elif ty == 'EnumProperty':
            enum = self.pkg.ref_name(r.i32())
            _, _, inner = self.prop()
            return name, dim, (T_ENUM, inner, enum)
        elif ty in ('ArrayProperty', 'SetProperty'):
            _, _, inner = self.prop()
            return name, dim, ((T_ARRAY if ty == 'ArrayProperty' else T_SET), inner)
        elif ty == 'MapProperty':
            _, _, k = self.prop()
            _, _, v = self.prop()
            return name, dim, (T_MAP, k, v)
        elif ty in ('DelegateProperty', 'MulticastInlineDelegateProperty',
                    'MulticastSparseDelegateProperty', 'MulticastDelegateProperty'):
            r.i32()
        if ty not in SIMPLE:
            raise ValueError('unsupported property type ' + ty)
        return name, dim, SIMPLE[ty]


def class_properties(path):
    """(class name, [(name, dim, type), ...]) of the BlueprintGeneratedClass in a .uasset.

    The ChildProperties list sits a little after the export start (after the
    property header, SuperStruct and Children); it is found by trying each
    offset for a count followed by that many well-formed FProperty records."""
    pkg = Package(path)
    for e in pkg.exports:
        if pkg.class_name(e) != 'BlueprintGeneratedClass':
            continue
        end = e['off'] + e['size']
        for start in range(e['off'], min(end, e['off'] + 400)):
            r = R(pkg.data, start)
            n = r.i32()
            if not 0 < n < 500:
                continue
            rd = _Reader(pkg, r)
            try:
                props = [rd.prop() for _ in range(n)]
            except (ValueError, IndexError, KeyError, UnicodeDecodeError, Exception):
                continue
            if r.p <= end:
                return e['name'], props
        raise ValueError('no ChildProperties found in ' + path)
    raise ValueError('no BlueprintGeneratedClass in ' + path)


def register_blueprint(usmap, path, super_name):
    """Add the blueprint class in `path` to `usmap` (super: an already known class)."""
    name, props = class_properties(path)
    entries, i = [], 0
    for pn, dim, ty in props:
        entries.append((i, dim, pn, ty))
        i += dim
    usmap.structs[name] = (super_name, entries, i)
    usmap._schema.clear()
    return name, props
