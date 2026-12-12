# A small DWARF reader and typed memory reader for xyno_async.py.
#
# Why not lldb's own type system: the line of an `.await` is only in the DWARF
# (`DW_AT_decl_line` of the member that holds the suspend-point struct inside a
# coroutine's variant part), and neither lldb's SB API nor its Rust formatters
# expose it. So the types are read here, straight from `.debug_info`, and the
# values from the process memory. No third-party module, no `lldb` import: the
# caller hands in the section bytes and a memory reader.
#
# Read only what is asked for: compile unit headers are scanned once, a type is
# parsed when its offset is first used. DWARF 4 and the DWARF 5 forms rustc and
# clang emit.

import re
import struct

# tags
T_ARRAY = 0x01
T_ENUMERATION = 0x04
T_FORMAL_PARAMETER = 0x05
T_LEXICAL_BLOCK = 0x0B
T_MEMBER = 0x0D
T_POINTER = 0x0F
T_REFERENCE = 0x10
T_COMPILE_UNIT = 0x11
T_STRUCTURE = 0x13
T_SUBROUTINE = 0x15
T_TYPEDEF = 0x16
T_UNION = 0x17
T_SUBRANGE = 0x21
T_BASE = 0x24
T_CONST = 0x26
T_ENUMERATOR = 0x28
T_SUBPROGRAM = 0x2E
T_TEMPLATE_TYPE = 0x2F
T_VARIANT = 0x19
T_VARIANT_PART = 0x33
T_VARIABLE = 0x34
T_VOLATILE = 0x35
T_NAMESPACE = 0x39

# attributes
A_NAME = 0x03
A_BYTE_SIZE = 0x0B
A_STMT_LIST = 0x10
A_COMP_DIR = 0x1B
A_CONST_VALUE = 0x1C
A_UPPER_BOUND = 0x2F
A_ABSTRACT_ORIGIN = 0x31
A_ARTIFICIAL = 0x34
A_COUNT = 0x37
A_DATA_MEMBER_LOCATION = 0x38
A_DECL_FILE = 0x3A
A_DECL_LINE = 0x3B
A_DECLARATION = 0x3C
A_ENCODING = 0x3E
A_SPECIFICATION = 0x47
A_TYPE = 0x49
A_DISCR = 0x15
A_DISCR_VALUE = 0x16
A_LINKAGE_NAME = 0x6E
A_STR_OFFSETS_BASE = 0x72

PARENT_TAGS = (T_NAMESPACE, T_STRUCTURE, T_UNION, T_ENUMERATION, T_SUBPROGRAM)


class DwarfError(Exception):
    pass


def uleb(data, pos):
    result = shift = 0
    while True:
        byte = data[pos]
        pos += 1
        result |= (byte & 0x7F) << shift
        if byte < 0x80:
            return result, pos
        shift += 7


def sleb(data, pos):
    result = shift = 0
    while True:
        byte = data[pos]
        pos += 1
        result |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            if byte & 0x40:
                result -= 1 << shift
            return result, pos


# form -> fixed size (None = variable)
_FIXED = {
    0x05: 2,  # data2
    0x06: 4,  # data4
    0x07: 8,  # data8
    0x0B: 1,  # data1
    0x0C: 1,  # flag
    0x11: 1,  # ref1
    0x12: 2,  # ref2
    0x13: 4,  # ref4
    0x14: 8,  # ref8
    0x19: 0,  # flag_present
    0x1C: 4,  # ref_sup4
    0x1E: 16,  # data16
    0x20: 8,  # ref_sig8
    0x21: 0,  # implicit_const
    0x25: 1,  # strx1
    0x26: 2,  # strx2
    0x27: 3,  # strx3
    0x28: 4,  # strx4
    0x29: 1,  # addrx1
    0x2A: 2,  # addrx2
    0x2B: 3,  # addrx3
    0x2C: 4,  # addrx4
}


class CU:
    __slots__ = ("start", "end", "die", "version", "abbrev_off", "addr_size", "offset_size", "attrs", "parents", "files")

    def __init__(self):
        self.attrs = None
        self.parents = None
        self.files = None


class DIE:
    __slots__ = ("offset", "tag", "attrs", "has_children", "next", "cu")

    def __init__(self, offset, tag, attrs, has_children, nxt, cu):
        self.offset, self.tag, self.attrs, self.has_children, self.next, self.cu = offset, tag, attrs, has_children, nxt, cu

    def get(self, attr, default=None):
        return self.attrs.get(attr, default)

    @property
    def name(self):
        return self.attrs.get(A_NAME)


class Dwarf:
    def __init__(self, sections):
        """sections: {"info": bytes, "abbrev": bytes, "str": bytes, "line": bytes,
        optional "line_str", "str_offsets"}"""
        self.info = sections["info"]
        self.abbrev = sections["abbrev"]
        self.str = sections.get("str", b"")
        self.line = sections.get("line", b"")
        self.line_str = sections.get("line_str", b"")
        self.str_offsets = sections.get("str_offsets", b"")
        self._cus = None
        self._starts = None
        self._abbrevs = {}
        self._dies = {}

    # ------------------------------------------------------------ units

    def cus(self):
        if self._cus is None:
            self._cus = []
            info, pos, n = self.info, 0, len(self.info)
            while pos + 11 <= n:
                cu = CU()
                cu.start = pos
                length = struct.unpack_from("<I", info, pos)[0]
                cu.offset_size = 4
                p = pos + 4
                if length == 0xFFFFFFFF:
                    length = struct.unpack_from("<Q", info, p)[0]
                    cu.offset_size = 8
                    p += 8
                if length == 0:
                    break
                cu.end = p + length
                cu.version = struct.unpack_from("<H", info, p)[0]
                p += 2
                off_fmt = "<I" if cu.offset_size == 4 else "<Q"
                if cu.version >= 5:
                    unit_type = info[p]
                    cu.addr_size = info[p + 1]
                    p += 2
                    cu.abbrev_off = struct.unpack_from(off_fmt, info, p)[0]
                    p += cu.offset_size
                    if unit_type in (4, 5):  # skeleton / split compile
                        p += 8
                    elif unit_type in (2, 6):  # type units
                        p += 8 + cu.offset_size
                else:
                    cu.abbrev_off = struct.unpack_from(off_fmt, info, p)[0]
                    p += cu.offset_size
                    cu.addr_size = info[p]
                    p += 1
                cu.die = p
                self._cus.append(cu)
                pos = cu.end
            self._starts = [c.start for c in self._cus]
        return self._cus

    def cu_of(self, offset):
        cus = self.cus()
        lo, hi = 0, len(cus) - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            cu = cus[mid]
            if offset < cu.start:
                hi = mid - 1
            elif offset >= cu.end:
                lo = mid + 1
            else:
                return cu
        raise DwarfError("no compile unit holds offset 0x%x" % offset)

    def abbrevs(self, off):
        table = self._abbrevs.get(off)
        if table is None:
            table = {}
            data, pos = self.abbrev, off
            while pos < len(data):
                code, pos = uleb(data, pos)
                if code == 0:
                    break
                tag, pos = uleb(data, pos)
                has_children = data[pos] != 0
                pos += 1
                specs = []
                while True:
                    attr, pos = uleb(data, pos)
                    form, pos = uleb(data, pos)
                    const = None
                    if form == 0x21:
                        const, pos = sleb(data, pos)
                    if attr == 0 and form == 0:
                        break
                    specs.append((attr, form, const))
                table[code] = (tag, has_children, specs)
            self._abbrevs[off] = table
        return table

    # ------------------------------------------------------------ attribute values

    def _cstr(self, data, off):
        end = data.find(b"\0", off)
        return data[off : end if end >= 0 else len(data)].decode("utf-8", "replace")

    def _value(self, cu, form, const, pos):
        info = self.info
        if form == 0x0E:  # strp
            off = int.from_bytes(info[pos : pos + cu.offset_size], "little")
            return self._cstr(self.str, off), pos + cu.offset_size
        if form == 0x13:  # ref4
            return cu.start + int.from_bytes(info[pos : pos + 4], "little"), pos + 4
        if form == 0x19:  # flag_present
            return True, pos
        if form == 0x21:
            return const, pos
        if form == 0x08:  # string
            end = info.index(b"\0", pos)
            return info[pos:end].decode("utf-8", "replace"), end + 1
        if form == 0x0D:  # sdata
            return sleb(info, pos)
        if form in (0x0F, 0x1A, 0x1B, 0x22, 0x23):  # udata, strx, addrx, loclistx, rnglistx
            v, pos = uleb(info, pos)
            if form == 0x1A:
                return self._strx(cu, v), pos
            return v, pos
        if form == 0x15:  # ref_udata
            v, pos = uleb(info, pos)
            return cu.start + v, pos
        if form in (0x11, 0x12, 0x14):  # ref1, ref2, ref8
            size = _FIXED[form]
            return cu.start + int.from_bytes(info[pos : pos + size], "little"), pos + size
        if form in (0x10, 0x17, 0x1D, 0x1F):  # ref_addr, sec_offset, strp_sup, line_strp
            size = cu.offset_size
            if form == 0x10 and cu.version == 2:
                size = cu.addr_size
            v = int.from_bytes(info[pos : pos + size], "little")
            if form == 0x1F:
                return self._cstr(self.line_str, v), pos + size
            return v, pos + size
        if form == 0x01:  # addr
            return int.from_bytes(info[pos : pos + cu.addr_size], "little"), pos + cu.addr_size
        if form in (0x18, 0x09):  # exprloc, block
            n, pos = uleb(info, pos)
            return bytes(info[pos : pos + n]), pos + n
        if form in (0x0A, 0x03, 0x04):  # block1, block2, block4
            w = {0x0A: 1, 0x03: 2, 0x04: 4}[form]
            n = int.from_bytes(info[pos : pos + w], "little")
            pos += w
            return bytes(info[pos : pos + n]), pos + n
        if form == 0x16:  # indirect
            real, pos = uleb(info, pos)
            return self._value(cu, real, const, pos)
        size = _FIXED.get(form)
        if size is None:
            raise DwarfError("unknown DWARF form 0x%x" % form)
        v = int.from_bytes(info[pos : pos + size], "little")
        if 0x25 <= form <= 0x28:
            return self._strx(cu, v), pos + size
        return v, pos + size

    def _strx(self, cu, index):
        base = self.unit_attrs(cu).get(A_STR_OFFSETS_BASE, 8) if cu.attrs is not None else 8
        at = base + index * cu.offset_size
        off = int.from_bytes(self.str_offsets[at : at + cu.offset_size], "little")
        return self._cstr(self.str, off)

    # ------------------------------------------------------------ DIEs

    def die(self, offset):
        """The DIE at `offset`, or None for the null entry that ends a child list."""
        d = self._dies.get(offset)
        if d is not None:
            return d
        cu = self.cu_of(offset)
        code, pos = uleb(self.info, offset)
        if code == 0:
            return None
        entry = self.abbrevs(cu.abbrev_off).get(code)
        if entry is None:
            raise DwarfError("bad abbreviation code %d at 0x%x" % (code, offset))
        tag, has_children, specs = entry
        attrs = {}
        for attr, form, const in specs:
            attrs[attr], pos = self._value(cu, form, const, pos)
        d = DIE(offset, tag, attrs, has_children, pos, cu)
        self._dies[offset] = d
        return d

    def end_of(self, d):
        """Offset just after `d` and everything below it."""
        pos = d.next
        if not d.has_children:
            return pos
        depth = 1
        while depth:
            child = self.die(pos)
            if child is None:
                depth -= 1
                pos += 1
            else:
                pos = child.next
                if child.has_children:
                    depth += 1
        return pos

    def children(self, d):
        if not d.has_children:
            return
        pos = d.next
        while True:
            child = self.die(pos)
            if child is None:
                return
            yield child
            pos = self.end_of(child)

    def unit_attrs(self, cu):
        if cu.attrs is None:
            cu.attrs = {}
            d = self.die(cu.die)
            cu.attrs = d.attrs
        return cu.attrs

    def parents(self, cu):
        """{offset: offset of the enclosing namespace / type / function} for the
        DIEs that carry a name path (one linear pass per unit, on demand)."""
        if cu.parents is None:
            cu.parents = {}
            stack = []
            pos = cu.die
            while pos < cu.end:
                d = self.die(pos)
                if d is None:
                    if stack:
                        stack.pop()
                    pos += 1
                    continue
                if d.tag in PARENT_TAGS and stack:
                    cu.parents[d.offset] = stack[-1]
                if d.has_children:
                    # a transparent scope keeps the enclosing name path
                    own = d.offset if d.tag in PARENT_TAGS else (stack[-1] if stack else None)
                    stack.append(own)
                elif d.tag not in PARENT_TAGS:
                    del self._dies[pos]  # leaves are not worth keeping
                pos = d.next
        return cu.parents

    def path(self, offset):
        """Qualified name of the DIE at `offset`: "app::{impl#0}::serve::{async_fn_env#0}"."""
        d = self.die(offset)
        parents = self.parents(d.cu)
        names = [d.name or "?"]
        at = parents.get(offset)
        while at is not None:
            p = self.die(at)
            names.append(p.name or "?")
            at = parents.get(at)
        return "::".join(reversed(names))

    def file(self, cu, index):
        """Path of DW_AT_decl_file number `index` of this unit."""
        if cu.files is None:
            cu.files = self._file_table(cu)
        return cu.files.get(index)

    def _file_table(self, cu):
        attrs = self.unit_attrs(cu)
        off = attrs.get(A_STMT_LIST)
        if off is None or not self.line:
            return {}
        data = self.line
        length = struct.unpack_from("<I", data, off)[0]
        pos, osize = off + 4, 4
        if length == 0xFFFFFFFF:
            pos, osize = off + 12, 8
        version = struct.unpack_from("<H", data, pos)[0]
        pos += 2
        if version >= 5:
            pos += 2  # address size, segment selector size
        pos += osize  # header length
        pos += 1  # minimum instruction length
        if version >= 4:
            pos += 1  # maximum operations per instruction
        pos += 3  # default_is_stmt, line_base, line_range
        opcode_base = data[pos]
        pos += opcode_base
        comp_dir = attrs.get(A_COMP_DIR, "")
        files = {}

        def join(directory, name):
            if name.startswith("/") or re.match(r"^[A-Za-z]:[\\/]", name):
                return name
            if directory and not (directory.startswith("/") or re.match(r"^[A-Za-z]:[\\/]", directory)):
                directory = comp_dir + "/" + directory
            return (directory or comp_dir) + "/" + name

        if version < 5:
            dirs = [comp_dir]
            while data[pos]:
                s = self._cstr(data, pos)
                pos = data.index(b"\0", pos) + 1
                dirs.append(s)
            pos += 1
            index = 1
            while data[pos]:
                name = self._cstr(data, pos)
                pos = data.index(b"\0", pos) + 1
                di, pos = uleb(data, pos)
                _, pos = uleb(data, pos)
                _, pos = uleb(data, pos)
                files[index] = join(dirs[di] if di < len(dirs) else "", name)
                index += 1
        else:

            def entries(pos):
                nfmt = data[pos]
                pos += 1
                fmt = []
                for _ in range(nfmt):
                    content, pos = uleb(data, pos)
                    form, pos = uleb(data, pos)
                    fmt.append((content, form))
                count, pos = uleb(data, pos)
                out = []
                for _ in range(count):
                    item = {}
                    for content, form in fmt:
                        if form == 0x1F:  # line_strp
                            v = int.from_bytes(data[pos : pos + osize], "little")
                            item[content] = self._cstr(self.line_str, v)
                            pos += osize
                        elif form == 0x0E:  # strp
                            v = int.from_bytes(data[pos : pos + osize], "little")
                            item[content] = self._cstr(self.str, v)
                            pos += osize
                        elif form == 0x08:
                            item[content] = self._cstr(data, pos)
                            pos = data.index(b"\0", pos) + 1
                        elif form == 0x0F:
                            item[content], pos = uleb(data, pos)
                        elif form in _FIXED:
                            pos += _FIXED[form]
                        else:
                            raise DwarfError("unknown line table form 0x%x" % form)
                    out.append(item)
                return out, pos

            dirs, pos = entries(pos)
            names, pos = entries(pos)
            for i, item in enumerate(names):
                di = item.get(2, 0)
                directory = dirs[di].get(1, "") if di < len(dirs) else ""
                files[i] = join(directory, item.get(1, "?"))
        return files


# ---------------------------------------------------------------- types


class Member:
    __slots__ = ("name", "type", "offset", "artificial", "file", "line")

    def __init__(self, name, type_, offset, artificial, file, line):
        self.name, self.type, self.offset = name, type_, offset
        self.artificial, self.file, self.line = artificial, file, line


class Type:
    """kind: struct | union | enum (C like) | base | pointer | array | other"""

    __slots__ = (
        "offset",
        "kind",
        "name",
        "size",
        "members",
        "discr",
        "variants",
        "templates",
        "target",
        "count",
        "encoding",
        "enumerators",
    )

    def __init__(self, offset, kind, name, size):
        self.offset, self.kind, self.name, self.size = offset, kind, name, size
        self.members = []
        self.discr = None  # Member holding the discriminant
        self.variants = None  # [(discr value or None, Member)]
        self.templates = {}
        self.target = None
        self.count = 0
        self.encoding = 0
        self.enumerators = {}

    def member(self, name):
        for m in self.members:
            if m.name == name:
                return m
        return None


class Types:
    def __init__(self, dwarf):
        self.dwarf = dwarf
        self._types = {}

    def _member(self, d):
        offset = d.get(A_DATA_MEMBER_LOCATION, 0)
        if isinstance(offset, bytes):  # DW_OP_plus_uconst
            offset = uleb(offset, 1)[0] if offset[:1] == b"\x23" else 0
        f = d.get(A_DECL_FILE)
        return Member(
            d.name or "",
            d.get(A_TYPE),
            offset,
            bool(d.get(A_ARTIFICIAL)),
            self.dwarf.file(d.cu, f) if f is not None else None,
            d.get(A_DECL_LINE),
        )

    def get(self, offset):
        t = self._types.get(offset)
        if t is None:
            t = self._parse(offset)
            self._types[offset] = t
        return t

    def _parse(self, offset):
        dw = self.dwarf
        if offset is None:
            return Type(None, "other", "()", 0)
        d = dw.die(offset)
        tag = d.tag
        if tag in (T_TYPEDEF, T_CONST, T_VOLATILE):
            return self.get(d.get(A_TYPE))
        if tag == T_BASE:
            t = Type(offset, "base", d.name or "?", d.get(A_BYTE_SIZE, 0))
            t.encoding = d.get(A_ENCODING, 0)
            return t
        if tag in (T_POINTER, T_REFERENCE):
            t = Type(offset, "pointer", d.name or "?", d.get(A_BYTE_SIZE, d.cu.addr_size))
            t.target = d.get(A_TYPE)
            return t
        if tag == T_ARRAY:
            t = Type(offset, "array", d.name or "", 0)
            t.target = d.get(A_TYPE)
            for c in dw.children(d):
                if c.tag == T_SUBRANGE:
                    count = c.get(A_COUNT)
                    if count is None:
                        count = c.get(A_UPPER_BOUND, -1) + 1
                    t.count = count if isinstance(count, int) else 0
            return t
        if tag == T_ENUMERATION:
            t = Type(offset, "enum", d.name or "?", d.get(A_BYTE_SIZE, 0))
            for c in dw.children(d):
                if c.tag == T_ENUMERATOR:
                    t.enumerators[c.get(A_CONST_VALUE)] = c.name
            return t
        if tag in (T_STRUCTURE, T_UNION):
            t = Type(offset, "struct" if tag == T_STRUCTURE else "union", d.name or "?", d.get(A_BYTE_SIZE, 0))
            for c in dw.children(d):
                if c.tag == T_MEMBER:
                    t.members.append(self._member(c))
                elif c.tag == T_TEMPLATE_TYPE:
                    t.templates[c.name] = c.get(A_TYPE)
                elif c.tag == T_VARIANT_PART:
                    self._variant_part(t, c)
            return t
        return Type(offset, "other", d.name or "?", d.get(A_BYTE_SIZE, 0))

    def _variant_part(self, t, part):
        dw = self.dwarf
        discr_ref = part.get(A_DISCR)
        t.variants = []
        for c in dw.children(part):
            if c.tag == T_MEMBER and c.offset == discr_ref:
                t.discr = self._member(c)
            elif c.tag == T_VARIANT:
                value = c.get(A_DISCR_VALUE)
                for m in dw.children(c):
                    if m.tag == T_MEMBER:
                        t.variants.append((value, self._member(m)))


# ---------------------------------------------------------------- values


class Value:
    """A typed location in the debuggee's memory."""

    __slots__ = ("ctx", "type", "addr")

    def __init__(self, ctx, type_, addr):
        self.ctx, self.type, self.addr = ctx, type_, addr

    def member(self, name):
        m = self.type.member(name)
        return None if m is None else self.at(m)

    def at(self, m):
        return Value(self.ctx, self.ctx.types.get(m.type), self.addr + m.offset)

    def uint(self, size=None):
        size = size or self.type.size or 8
        return int.from_bytes(self.ctx.read(self.addr, size), "little")

    def deref(self):
        """Pointee of a pointer value, or None for a null pointer."""
        p = self.uint(self.type.size or 8)
        if p == 0:
            return None
        return Value(self.ctx, self.ctx.types.get(self.type.target), p)

    def variant(self):
        """(discriminant value or None, Member) of the live variant of a Rust enum."""
        t = self.type
        if t.variants is None:
            return None
        if t.discr is None:
            return t.variants[0] if t.variants else None
        dt = self.ctx.types.get(t.discr.type)
        size = dt.size or 1
        tag = int.from_bytes(self.ctx.read(self.addr + t.discr.offset, size), "little")
        default = None
        for value, member in t.variants:
            if value is None:
                default = (value, member)
            elif (value & ((1 << (8 * size)) - 1)) == tag:
                return (value, member)
        return default

    def elements(self, limit=4096):
        """Elements of an array value."""
        et = self.ctx.types.get(self.type.target)
        for i in range(min(self.type.count, limit)):
            yield Value(self.ctx, et, self.addr + i * et.size)


class Memory:
    def __init__(self, types, read):
        self.types = types
        self._read = read

    def read(self, addr, size):
        data = self._read(addr, size)
        if data is None or len(data) != size:
            raise DwarfError("cannot read %d bytes at 0x%x" % (size, addr))
        return data

    def value(self, type_offset, addr):
        return Value(self, self.types.get(type_offset), addr)
