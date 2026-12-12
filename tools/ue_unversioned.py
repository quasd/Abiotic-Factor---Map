"""Minimal reader for cooked, unversioned UE 5.4 packages (retoc to-legacy output)
using a .usmap schema dump (UE4SS: Keybinds mod, DumpUSMAP).

Only what tools/level_points.py needs: name/import/export tables and the
unversioned tagged-property block at the start of each export. Values of most
types are decoded; anything unknown raises, and the caller skips that export.
"""
import struct

# ---------------------------------------------------------------- usmap
T_BYTE, T_BOOL, T_INT, T_FLOAT, T_OBJECT, T_NAME, T_DELEGATE, T_DOUBLE, T_ARRAY, T_STRUCT, \
    T_STR, T_TEXT, T_INTERFACE, T_MCDELEGATE, T_WEAKOBJ, T_LAZYOBJ, T_ASSETOBJ, T_SOFTOBJ, \
    T_UINT64, T_UINT32, T_UINT16, T_INT64, T_INT16, T_INT8, T_MAP, T_SET, T_ENUM, T_FIELDPATH, \
    T_OPTIONAL, T_UTF8STR, T_ANSISTR = range(31)


class R:
    def __init__(self, d, p=0):
        self.d, self.p = d, p

    def u8(self):
        v = self.d[self.p]; self.p += 1; return v

    def s8(self):
        v = struct.unpack_from('<b', self.d, self.p)[0]; self.p += 1; return v

    def u16(self):
        v = struct.unpack_from('<H', self.d, self.p)[0]; self.p += 2; return v

    def i16(self):
        v = struct.unpack_from('<h', self.d, self.p)[0]; self.p += 2; return v

    def u32(self):
        v = struct.unpack_from('<I', self.d, self.p)[0]; self.p += 4; return v

    def i32(self):
        v = struct.unpack_from('<i', self.d, self.p)[0]; self.p += 4; return v

    def i64(self):
        v = struct.unpack_from('<q', self.d, self.p)[0]; self.p += 8; return v

    def u64(self):
        v = struct.unpack_from('<Q', self.d, self.p)[0]; self.p += 8; return v

    def f32(self):
        v = struct.unpack_from('<f', self.d, self.p)[0]; self.p += 4; return v

    def f64(self):
        v = struct.unpack_from('<d', self.d, self.p)[0]; self.p += 8; return v

    def raw(self, n):
        v = self.d[self.p:self.p + n]; self.p += n; return v

    def fstring(self):
        n = self.i32()
        if n == 0:
            return ''
        if n < 0:
            s = self.raw(-2 * n).decode('utf-16le', 'replace'); return s[:-1]
        if n > 1 << 20:
            raise ValueError('bad string length %d' % n)
        return self.raw(n)[:-1].decode('latin1')


class Usmap:
    def __init__(self, path):
        d = open(path, 'rb').read()
        r = R(d)
        assert r.u16() == 0x30C4, 'not a usmap'
        ver = r.u8()
        if ver >= 1:   # PackageVersioning
            if r.i32():
                r.i32(); r.i32()
                n = r.i32(); r.raw(20 * n)
                r.u32()
        comp = r.u8()
        csize, dsize = r.u32(), r.u32()
        assert comp == 0, 'compressed usmap not supported'
        r = R(r.raw(csize))
        self.names = []
        for _ in range(r.u32()):
            n = r.u8() if ver < 3 else r.u16()   # LongFName from v3
            self.names.append(r.raw(n).decode('latin1'))
        self.enums = {}
        for _ in range(r.u32()):
            en = self.names[r.u32()]
            cnt = r.u8() if ver < 4 else r.u16()
            self.enums[en] = [self.names[r.u32()] for _ in range(cnt)]
        self.structs = {}
        for _ in range(r.u32()):
            name = self.names[r.u32()]
            sup = r.u32()
            sup = None if sup == 0xFFFFFFFF else self.names[sup]
            total = r.u16()            # schema slots incl. array dims and unserialized props
            nser = r.u16()
            props = []
            for _ in range(nser):
                idx, dim, pname = r.u16(), r.u8(), self.names[r.u32()]
                props.append((idx, dim, pname, self._type(r)))
            self.structs[name] = (sup, props, total)
        self._schema = {}

    def _type(self, r):
        t = r.u8()
        if t == T_ENUM:
            inner = self._type(r); return (t, inner, self.names[r.u32()])
        if t == T_STRUCT:
            return (t, self.names[r.u32()])
        if t in (T_ARRAY, T_SET, T_OPTIONAL):
            return (t, self._type(r))
        if t == T_MAP:
            k = self._type(r); return (t, k, self._type(r))
        return (t,)

    def schema(self, struct_name):
        """Flat list: schema index -> (prop name, type).

        Cooked unversioned data for this game indexes the most derived class
        first, then each super (checked against StaticMeshComponent exports)."""
        s = self._schema.get(struct_name)
        if s is not None:
            return s
        chain, n = [], struct_name
        while n is not None:
            if n not in self.structs:
                raise KeyError('struct not in usmap: ' + n)
            chain.append(n); n = self.structs[n][0]
        out = []
        for n in chain:
            base = len(out)
            _, props, total = self.structs[n]
            total = max([total] + [i + d for i, d, _, _ in props])
            seg = [None] * total
            for i, d, pn, ty in props:
                for k in range(d):
                    seg[i + k] = (pn if d == 1 else '%s[%d]' % (pn, k), ty)
            out.extend(seg)
        self._schema[struct_name] = out
        return out


# ---------------------------------------------------------------- package
class Package:
    """Legacy (uasset/umap + uexp) package from retoc to-legacy, UE 5.4 cooked."""

    def __init__(self, path):
        self.head = open(path, 'rb').read()
        uexp = path.rsplit('.', 1)[0] + '.uexp'
        self.data = self.head + open(uexp, 'rb').read()
        r = R(self.head)
        assert r.u32() == 0x9E2A83C1
        assert r.i32() == -8
        # Layout verified against retoc output (see docs/NOTES.md): fixed offsets.
        r.p = 0x20
        r.fstring()                                  # folder name
        r.u32()                                      # package flags
        name_count, name_off = r.i32(), r.i32()
        r.i32(); r.i32()                             # soft object paths
        r.i32(); r.i32()                             # gatherable text
        exp_count, exp_off = r.i32(), r.i32()
        imp_count, imp_off = r.i32(), r.i32()
        r = R(self.head, name_off)
        self.names = []
        for _ in range(name_count):
            self.names.append(r.fstring()); r.u32()  # + hash
        r = R(self.head, imp_off)
        self.imports = []
        for _ in range(imp_count):
            cpkg, cname, outer, oname = self._fn(r), self._fn(r), r.i32(), self._fn(r)
            r.i32()                                  # bImportOptional
            self.imports.append({'class': cname, 'outer': outer, 'name': oname})
        r = R(self.head, exp_off)
        self.exports = []
        for _ in range(exp_count):
            st = r.p
            cls, sup, tmpl, outer = r.i32(), r.i32(), r.i32(), r.i32()
            name = self._fn(r)
            flags = r.u32()
            size, off = r.i64(), r.i64()
            r.p = st + 96
            self.exports.append({'class': cls, 'outer': outer, 'name': name, 'flags': flags,
                                 'size': size, 'off': off, 'template': tmpl})

    def _fn(self, r):
        i, n = r.i32(), r.i32()
        s = self.names[i]
        return s if n == 0 else '%s_%d' % (s, n - 1)

    def ref_name(self, idx):
        if 0 < idx <= len(self.exports):
            return self.exports[idx - 1]['name']
        if 0 < -idx <= len(self.imports):
            return self.imports[-idx - 1]['name']
        return None

    def class_name(self, e):
        return self.ref_name(e['class'])

    def import_path(self, idx):
        parts = []
        while idx < 0:
            imp = self.imports[-idx - 1]
            parts.append(imp['name']); idx = imp['outer']
        return '.'.join(reversed(parts))


# ---------------------------------------------------------------- unversioned properties
NATIVE = {
    'Vector': 24, 'Vector2D': 16, 'Vector4': 32, 'Rotator': 24, 'Quat': 32, 'Color': 4,
    'LinearColor': 16, 'Guid': 16, 'IntPoint': 8, 'IntVector': 12, 'DateTime': 8,
    'Timespan': 8, 'FrameNumber': 4, 'Plane': 32, 'Matrix': 128, 'Box': 49, 'Box2D': 33,
    'Vector3f': 12, 'Vector2f': 8, 'Rotator3f': 12, 'IntVector2': 8,
    'NavAgentSelector': 4, 'Sphere': 32, 'Box3f': 25, 'Int32Point': 8,
}


class Props:
    def __init__(self, usmap, pkg):
        self.u, self.pkg = usmap, pkg

    def read_struct(self, r, struct_name):
        if struct_name in NATIVE:
            raw = r.raw(NATIVE[struct_name])
            if struct_name in ('Vector', 'Rotator'):
                return struct.unpack('<3d', raw)
            if struct_name == 'Quat':
                return struct.unpack('<4d', raw)
            return raw
        if struct_name == 'SoftObjectPath' or struct_name == 'SoftClassPath':
            return self._softpath(r)
        if struct_name == 'GameplayTagContainer':
            return [self.pkg._fn(r) for _ in range(r.i32())]
        if struct_name in ('PerPlatformFloat', 'PerPlatformInt', 'PerPlatformBool', 'PerPlatformFrameRate'):
            cooked = r.u8()
            return {'PerPlatformFloat': r.f32, 'PerPlatformInt': r.i32,
                    'PerPlatformBool': r.u8}.get(struct_name, r.i32)()
        if struct_name == 'PerQualityLevelInt':
            r.i32(); r.i32(); n = r.i32(); r.raw(8 * n); return None
        if struct_name in ('UniqueNetIdRepl',):
            n = r.i32(); r.raw(n); return None
        return self.read_props(r, struct_name)

    def _softpath(self, r):
        a, b = self.pkg._fn(r), self.pkg._fn(r)
        return '%s.%s:%s' % (a, b, r.fstring())

    def read_text(self, r):
        r.u32()
        h = r.s8()
        if h == -1:
            if r.i32():
                return r.fstring()
            return ''
        if h == 0:
            r.fstring(); r.fstring(); return r.fstring()
        if h == 11:
            self.pkg._fn(r); return r.fstring()
        if h in (1, 2, 3):                          # Named / Ordered / Argument format
            fmt = self.read_text(r)
            args = {}
            for k in range(r.i32()):
                key = str(k) if h == 2 else r.fstring()
                args[key] = self._format_arg(r)
            for key, v in args.items():
                fmt = fmt.replace('{%s}' % key, str(v))
            return fmt
        raise ValueError('FText history %d' % h)

    def _format_arg(self, r):
        t = r.u8()
        if t == 0: return r.i64()
        if t == 1: return r.u64()
        if t == 2: return r.f32()
        if t == 3: return r.f64()
        if t == 4: return self.read_text(r)
        if t == 5: return r.s8()
        raise ValueError('format argument type %d' % t)

    def read_value(self, r, ty, in_container=False):
        t = ty[0]
        if t == T_BOOL: return r.u8() != 0
        if t == T_BYTE: return r.u8()
        if t == T_INT8: return r.s8()
        if t == T_INT16: return r.i16()
        if t == T_UINT16: return r.u16()
        if t == T_INT: return r.i32()
        if t == T_UINT32: return r.u32()
        if t == T_INT64: return r.i64()
        if t == T_UINT64: return r.u64()
        if t == T_FLOAT: return r.f32()
        if t == T_DOUBLE: return r.f64()
        if t in (T_OBJECT, T_INTERFACE, T_WEAKOBJ): return r.i32()
        if t == T_LAZYOBJ: return r.raw(16)
        if t in (T_SOFTOBJ, T_ASSETOBJ): return self._softpath(r)
        if t == T_NAME: return self.pkg._fn(r)
        if t in (T_STR, T_UTF8STR, T_ANSISTR): return r.fstring()
        if t == T_TEXT: return self.read_text(r)
        if t == T_DELEGATE: r.i32(); return self.pkg._fn(r)
        if t == T_MCDELEGATE:
            for _ in range(r.i32()): r.i32(); self.pkg._fn(r)
            return None
        if t == T_FIELDPATH:
            for _ in range(r.i32()): self.pkg._fn(r)
            r.i32(); return None
        if t == T_ENUM:
            inner = ty[1]
            if inner[0] == T_BYTE or inner[0] == T_ENUM: return r.u8()
            return self.read_value(r, inner)
        if t == T_STRUCT: return self.read_struct(r, ty[1])
        if t == T_ARRAY:
            n = r.i32()
            if n < 0 or n > 10_000_000: raise ValueError('bad array size')
            return [self.read_value(r, ty[1], True) for _ in range(n)]
        if t == T_SET:
            for _ in range(r.i32()): self.read_value(r, ty[1], True)
            return [self.read_value(r, ty[1], True) for _ in range(r.i32())]
        if t == T_MAP:
            for _ in range(r.i32()): self.read_value(r, ty[1], True)
            return [(self.read_value(r, ty[1], True), self.read_value(r, ty[2], True)) for _ in range(r.i32())]
        if t == T_OPTIONAL:
            return self.read_value(r, ty[1]) if r.u8() else None
        raise ValueError('type %d' % t)

    def read_props(self, r, struct_name, wanted=None):
        """Unversioned property block -> {name: value}. Stops early once all
        `wanted` names are read (values after them are not parsed)."""
        schema = self.u.schema(struct_name)
        frags = []
        while True:
            f = r.u16()
            frags.append((f & 0x7F, bool(f & 0x80), f >> 9))
            if f & 0x100:
                break
        nz = sum(v for _, z, v in frags if z)
        zero = []
        if nz:
            if nz <= 8: bits = r.u8()
            elif nz <= 16: bits = r.u16()
            else:
                words = (nz + 31) // 32
                bits = 0
                for k in range(words): bits |= r.u32() << (32 * k)
            zero = [(bits >> k) & 1 for k in range(nz)]
        out, idx, zi = {}, 0, 0
        for skip, hasz, num in frags:
            idx += skip
            for _ in range(num):
                isz = False
                if hasz:
                    isz = zero[zi] == 1; zi += 1
                if idx >= len(schema) or schema[idx] is None:
                    raise ValueError('schema index %d out of range for %s' % (idx, struct_name))
                pname, ty = schema[idx]
                if not isz:
                    out[pname] = self.read_value(r, ty)
                idx += 1
                if wanted is not None and all(w in out for w in wanted):
                    return out
        return out
