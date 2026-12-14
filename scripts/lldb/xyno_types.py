"""Rust type names for the debugger (used by lua/config/dap_types.lua).

lldb reads DWARF into its clang type system, which has no Rust names for the builtin types: `u16` becomes
`unsigned short`, `usize` and `u64` both become `unsigned long`, and every reference, box and raw pointer is
a C `T *`. The names rustc wrote are still in `.debug_info`, so this command reads the type of each value
there: the local's declaration, then the member / element / pointee types along the path of the value.

    xyno-types --in FILE --out FILE

FILE in: {"ip": "0x..", "items": [{"path": ["p", "f"], "deref": 0, "ref": 0}, ...]}; `path` is the local's
name followed by the child names CodeLLDB shows ("a", "[0]", "*x", "0"). FILE out: a list with the Rust name
of each item, or null where the debug info does not say (a computed expression, a PDB build).

An item with "address": true answers where the value's bytes are instead (lua/config/dap_memory.lua):
{"address": "0x..", "size": n, "type": name}: what a reference, box or raw pointer points at, the buffer of
a Vec, String or slice, else the local itself. Without DWARF (an MSVC build) the answer comes from lldb's own
view of the value and "c" is true: the name is in C's words.
"""

import json
import os
import re
import shlex
import sys

import lldb

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import xyno_async as A  # noqa: E402  (the DWARF sections of a module, ELF, Mach-O dSYM)
import xyno_dwarf as D  # noqa: E402

_modules = {}
_variables = {}

_INDEX = re.compile(r"^\[(\d+)\]$")


def _module(sbmodule):
    key = str(sbmodule.GetFileSpec())
    if key not in _modules:
        try:
            _modules[key] = A.Module(sbmodule)
        except A.NoDebugInfo:
            _modules[key] = None
    return _modules[key]


def _function_variables(module, function):
    """{name: [(type offset, declaration line)]} of the parameters and locals of a subprogram."""
    key = (id(module), function)
    if key not in _variables:
        dw = module.dwarf
        out = {}

        def walk(d):
            for c in dw.children(d):
                if c.tag in (D.T_FORMAL_PARAMETER, D.T_VARIABLE):
                    name, type_, line = c.name, c.get(D.A_TYPE), c.get(D.A_DECL_LINE)
                    origin = c.get(D.A_ABSTRACT_ORIGIN)
                    if origin is not None:
                        o = dw.die(origin)
                        name = name or o.name
                        type_ = type_ if type_ is not None else o.get(D.A_TYPE)
                        line = line if line is not None else o.get(D.A_DECL_LINE)
                    out.setdefault(name, []).append((type_, line))
                elif c.has_children:
                    walk(c)

        walk(dw.die(function))
        _variables[key] = out
    return _variables[key]


class Node:
    """A Rust type on the way down a path: a DIE offset (or a name we build), and where the value is."""

    __slots__ = ("offset", "name", "address")

    def __init__(self, offset=None, address=None, name=None):
        self.offset, self.address, self.name = offset, address, name


class Frame:
    def __init__(self, target, frame):
        self.process = target.GetProcess()
        self.frame = frame
        symbol = frame.GetSymbol()
        if not symbol.IsValid():
            raise LookupError("no symbol")
        start = symbol.GetStartAddress()
        self.module = _module(start.GetModule())
        if self.module is None:
            raise LookupError("no DWARF")
        self.function = self.module.function(start.GetFileAddress())
        if self.function is None:
            raise LookupError("no subprogram")
        self.types = self.module.types

    # ------------------------------------------------------------ values

    def _read(self, addr, size):
        err = lldb.SBError()
        data = self.process.ReadMemory(addr, size, err) if size else b""
        return data if err.Success() else None

    def _uint(self, addr, size=8):
        if addr is None:
            return None
        data = self._read(addr, size)
        return None if data is None else int.from_bytes(data, "little")

    def root(self, name):
        """The local the debugger means by `name` here: the innermost one, told apart from a shadowed one by
        the line it is declared on."""
        candidates = _function_variables(self.module, self.function).get(name)
        if not candidates:
            return None
        value = self.frame.FindVariable(name)
        address = None
        if value.IsValid():
            raw = value.GetNonSyntheticValue()
            at = raw.GetLoadAddress()
            if at != lldb.LLDB_INVALID_ADDRESS:
                address = at
            line = value.GetDeclaration().GetLine()
            declared = [c for c in candidates if c[1] == line]
            candidates = declared or candidates
        kinds = {c[0] for c in candidates}
        return Node(kinds.pop(), address) if len(kinds) == 1 else None

    # ------------------------------------------------------------ walking

    def _type(self, node):
        return None if node.offset is None else self.types.get(node.offset)

    def deref(self, node):
        t = self._type(node)
        if t is None or t.kind != "pointer" or t.target is None:
            return None
        return Node(t.target, self._uint(node.address, t.size or 8) or None)

    def child(self, node, name):
        if name == "[raw]":
            return node
        if name.startswith("*"):
            return self.deref(node)
        t = self._type(node)
        for _ in range(8):  # through references and boxes, as the debugger shows their fields directly
            if t is None or t.kind != "pointer":
                break
            node = self.deref(node)
            t = None if node is None else self._type(node)
        if t is None:
            return None
        index = _INDEX.match(name)
        if index:
            return self.element(node, t, int(index.group(1)))
        return self.field(node, t, name)

    def _at(self, node, member):
        address = None if node.address is None else node.address + member.offset
        return Node(member.type, address)

    def field(self, node, t, name):
        names = (name, "__" + name) if name.isdigit() else (name,)
        if t.variants is not None:
            held = []
            for _, variant in t.variants:
                inner = self.types.get(variant.type)
                for n in names:
                    member = inner.member(n)
                    if member is not None:
                        held.append((variant, member))
            if len({m.type for _, m in held}) > 1 and node.address is not None:
                live = D.Value(D.Memory(self.types, self._read), t, node.address).variant()
                held = [(v, m) for v, m in held if live and v.offset == live[1].offset and v.type == live[1].type]
            if len({m.type for _, m in held}) != 1:
                return None
            variant, member = held[0]
            return self._at(self._at(node, variant), member)
        for n in names:
            member = t.member(n)
            if member is not None:
                return self._at(node, member)
        # what a pretty printer adds for the content of a smart pointer or cell (`Rc` shows `value`)
        if name in ("value", "data") and t.templates.get("T") is not None:
            return Node(t.templates["T"])
        return None

    def element(self, node, t, i):
        if t.kind == "array":
            et = self.types.get(t.target)
            address = None if node.address is None else node.address + i * et.size
            return Node(t.target, address)
        name = t.name or ""
        if name == "String":
            return Node(name="u8")
        if name.startswith("HashMap<") or name.startswith("BTreeMap<"):
            k, v = t.templates.get("K"), t.templates.get("V")
            if k is None or v is None:
                return None
            return Node(name="(%s, %s)" % (self.name(Node(k)), self.name(Node(v))), offset=None)
        data = t.member("data_ptr")  # a slice
        if data is not None:
            pointer = self.types.get(data.type)
            if pointer.kind != "pointer":
                return None
            base = None if node.address is None else self._uint(node.address + data.offset, 8)
            et = Node(pointer.target)
            return Node(pointer.target, None if not base else base + i * self.size_of(et))
        element = t.templates.get("T")
        if element is None:
            return None
        address = None
        if name.startswith("Vec<"):
            where = self.bytes_of(node)
            address = None if where is None else where[0] + i * self.size_of(Node(element))
        return Node(element, address)

    # ------------------------------------------------------------ names

    def name(self, node, depth=0):
        if node is None:
            return None
        if node.offset is None:
            return node.name
        t = self.types.get(node.offset)
        if t.kind == "array":
            inner = self.name(Node(t.target), depth + 1)
            return None if inner is None else "[%s; %d]" % (inner, t.count)
        if t.kind == "pointer" and t.name in (None, "?"):
            inner = self.name(Node(t.target), depth + 1) if depth < 8 and t.target is not None else None
            return None if inner is None else "*const " + inner
        return None if t.name in (None, "", "?") else t.name

    # ------------------------------------------------------------ addresses

    def size_of(self, node):
        if node.offset is None:
            return 1 if node.name == "u8" else 0
        t = self.types.get(node.offset)
        if t.kind == "array":
            return t.count * self.size_of(Node(t.target))
        return t.size or 0

    def _first_pointer(self, node, depth=0):
        """The buffer pointer inside a Vec or String (`buf.inner.ptr.pointer.pointer`, whatever std calls it)."""
        t = self.types.get(node.offset)
        if t.kind == "pointer":
            return self._uint(node.address, t.size or 8)
        if t.kind == "struct" and depth < 8:
            for member in t.members:
                if member.name == "len":
                    continue
                found = self._first_pointer(self._at(node, member), depth + 1)
                if found:
                    return found
        return None

    def bytes_of(self, node):
        """(address, size) of the bytes a memory view of this value shows."""
        if node is None or node.offset is None or node.address is None:
            return None
        t = self.types.get(node.offset)
        name = t.name or ""
        if t.kind == "pointer":
            target = self.deref(node)
            if target is None or target.address is None:
                return None
            return self.bytes_of(target) or (target.address, self.size_of(target))
        data, length = t.member("data_ptr"), t.member("length")
        if data is not None and length is not None:  # &[T], &str, Box<[T]>
            pointer = self.types.get(data.type)
            address = self._uint(node.address + data.offset, 8)
            n = self._uint(node.address + length.offset, 8)
            unit = self.size_of(Node(pointer.target)) if pointer.kind == "pointer" else 1
            return None if not address or n is None else (address, n * unit)
        if name == "String" or name.startswith("Vec<"):
            vec = self.field(node, t, "vec") if name == "String" else node
            vt = None if vec is None else self.types.get(vec.offset)
            buf = None if vt is None else vt.member("buf")
            length = None if vt is None else vt.member("len")
            if buf is None or length is None:
                return None
            address = self._first_pointer(self._at(vec, buf))
            n = self._uint(vec.address + length.offset, 8)
            element = vt.templates.get("T")
            unit = self.size_of(Node(element)) if element is not None else 1
            return None if not address or n is None else (address, n * unit)
        return node.address, self.size_of(node)

    def resolve(self, item):
        node = self.walk(item)
        if item.get("address"):
            where = self.bytes_of(node)
            if where is None:
                return None
            return {"address": "0x%x" % where[0], "size": where[1], "type": self.name(node)}
        name = self.name(node)
        if name is None:
            return None
        return "&" * item.get("ref", 0) + name

    def walk(self, item):
        path = item.get("path") or []
        if not path:
            return None
        node = self.root(path[0])
        # children of a map entry: (key, value) built from the map's parameters
        entry = None
        for part in path[1:]:
            if node is None:
                return None
            if entry is not None:
                k, v = entry
                node, entry = (Node(k) if part == "0" else Node(v) if part == "1" else None), None
                continue
            t = self._type(node)
            if t is not None and _INDEX.match(part) and (t.name or "").startswith(("HashMap<", "BTreeMap<")):
                entry = (t.templates.get("K"), t.templates.get("V"))
                node = self.element(node, t, 0)
                continue
            node = self.child(node, part)
        for _ in range(item.get("deref", 0)):
            node = None if node is None else self.deref(node)
        return node


# ---------------------------------------------------------------- bytes without DWARF (an MSVC build)
# PDB has no Rust names, but lldb knows the layout: addresses and sizes come from its own view of the value.


def _sb_child(value, name):
    if name == "[raw]":
        return value
    if name.startswith("*"):
        return value.Dereference()
    index = _INDEX.match(name)
    if index:
        return value.GetChildAtIndex(int(index.group(1)))
    for n in (name, "__" + name) if name.isdigit() else (name,):
        child = value.GetChildMemberWithName(n)
        if child.IsValid():
            return child
    return value.GetNonSyntheticValue().GetChildMemberWithName(name)


def _sb_pointer(value, depth=0):
    """The buffer pointer inside a Vec or String, as the DWARF walk's _first_pointer."""
    if value.GetType().GetCanonicalType().IsPointerType():
        return value.GetValueAsUnsigned()
    if depth < 8:
        for i in range(value.GetNumChildren()):
            child = value.GetChildAtIndex(i)
            if child.GetName() != "len":
                found = _sb_pointer(child, depth + 1)
                if found:
                    return found
    return None


def _sb_bytes(value, depth=0):
    """(address, size) of the bytes a memory view of this SBValue shows."""
    if value is None or not value.IsValid() or depth > 4:
        return None
    raw = value.GetNonSyntheticValue()
    kind = raw.GetType().GetCanonicalType()
    if kind.IsPointerType() or kind.IsReferenceType():
        target = raw.Dereference()
        address = raw.GetValueAsUnsigned()
        if not target.IsValid() or not address:
            return None
        return _sb_bytes(target, depth + 1) or (address, target.GetByteSize())
    data, length = raw.GetChildMemberWithName("data_ptr"), raw.GetChildMemberWithName("length")
    if data.IsValid() and length.IsValid():  # &[T], &str, Box<[T]>
        address = data.GetValueAsUnsigned()
        unit = data.GetType().GetPointeeType().GetByteSize()
        return (address, length.GetValueAsUnsigned() * unit) if address else None
    name = raw.GetTypeName() or ""
    name = name.split("<", 1)[0].rsplit("::", 1)[-1]
    if name in ("String", "Vec"):
        vec = raw.GetChildMemberWithName("vec") if name == "String" else raw
        buf, length = vec.GetChildMemberWithName("buf"), vec.GetChildMemberWithName("len")
        if not buf.IsValid() or not length.IsValid():
            return None
        address, n, unit = _sb_pointer(buf), length.GetValueAsUnsigned(), 1
        if name == "Vec" and n:
            # the pointer in a RawVec is to bytes: the element's size is the formatter's first child's
            unit = value.GetChildAtIndex(0).GetByteSize()
        return (address, n * unit) if address and unit else None
    address = raw.GetLoadAddress()
    if address == lldb.LLDB_INVALID_ADDRESS:
        return None
    return address, raw.GetByteSize()


def _sb_address(frame, item):
    path = item.get("path") or []
    if not path:
        return None
    value = frame.FindVariable(path[0])
    for part in path[1:]:
        if not value.IsValid():
            return None
        value = _sb_child(value, part)
    for _ in range(item.get("deref", 0)):
        value = value.Dereference()
    where = _sb_bytes(value)
    if where is None:
        return None
    return {"address": "0x%x" % where[0], "size": where[1], "type": value.GetTypeName(), "c": True}


def _frame_at(target, ip):
    process = target.GetProcess()
    selected = process.GetSelectedThread().GetSelectedFrame()
    if ip is None or selected.GetPC() == ip:
        return selected
    for thread in process:
        for frame in thread:
            if frame.GetPC() == ip:
                return frame
    return None


def command(debugger, args, result, internal_dict):
    options = shlex.split(args or "")
    source = options[options.index("--in") + 1]
    out = options[options.index("--out") + 1]
    with open(source, encoding="utf-8") as f:
        query = json.load(f)
    items = query.get("items") or []
    names = [None] * len(items)
    try:
        ip = query.get("ip")
        target = debugger.GetSelectedTarget()
        frame = _frame_at(target, None if ip is None else int(ip, 16))
        if frame is not None and frame.IsValid():
            try:
                context = Frame(target, frame)
            except LookupError:  # no DWARF: addresses still have an answer, names do not
                context = None
            for i, item in enumerate(items):
                try:
                    if context is not None:
                        names[i] = context.resolve(item)
                    elif item.get("address"):
                        names[i] = _sb_address(frame, item)
                except (D.DwarfError, IndexError, KeyError, AttributeError, TypeError):
                    names[i] = None
    except ValueError:  # an instruction pointer that is not a number
        pass
    with open(out, "w", encoding="utf-8") as f:
        json.dump(names, f)


def __lldb_init_module(debugger, internal_dict):
    debugger.HandleCommand("command script add -o -f %s.command xyno-types" % __name__)
