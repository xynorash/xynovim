# The async view of a stopped tokio program, for lldb / CodeLLDB:
#
#   (lldb) command script import .../xyno_async.py
#   (lldb) xyno-async           a readable listing of every task and its await chain
#   (lldb) xyno-async --json    the same as one line "XYNO_ASYNC_JSON {...}"
#   (lldb) xyno-async --out F   that line written to file F (the editor's view: nothing in the console)
#
# A debugger sees threads; a suspended tokio task is on no thread, it is a heap
# object. This walks the runtime's own task list and decodes each task's state
# machine:
#
#   * the runtime handle(s) and `LocalSet`s are found in the variables of the
#     frames of every thread (worker loops, `block_on`, `run_until`),
#   * `handle.shared.owned` is a set of linked lists of task headers; the header's
#     vtable names the `poll` instantiation, and with it the types of the task's
#     cell (future, scheduler),
#   * a compiler-generated future is an enum: the live variant is the suspend
#     point, its `DW_AT_decl_line` the line of that `.await`, its `__awaitee` the
#     future being waited on. Followed down to the leaf, through `Box<dyn
#     Future>`, `join!`, `select!`, `FuturesUnordered` and join handles,
#   * the future passed to `block_on` (main, a `#[tokio::test]`) is listed too,
#   * a task that is being polled right now gets the real stack of its thread.
#
# The types come from DWARF (see xyno_dwarf.py), the values from process memory.
# Needs debug info; PDB (the MSVC toolchain) has no DWARF and is reported as such.

import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile

import lldb

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import xyno_dwarf as D  # noqa: E402

# the struct name of a compiler-made future (matched at the start: `Pin<&mut {..}>` names one too)
COROUTINE = re.compile(r"\{(async_fn|async_block|async_closure)_env#\d+\}")
MARKER = "XYNO_ASYNC_JSON "

RUNNING, COMPLETE, NOTIFIED, CANCELLED = 1, 2, 4, 32

# one-field wrappers around the future that is really polled
WRAPPERS = ("Pin<", "Coop<", "Cooperative<")
# futures that only forward to what they hold: their children take their place
ADAPTERS = ("Pin<", "Box<", "Cooperative<", "Coop<", "MaybeDone<", "Fuse<", "Instrumented<", "IntoFuture")
# macros whose expansion holds the `.await`: the DWARF line is inside the macro, the reader wants the call
AWAITING_MACROS = ("select", "join", "try_join")


def is_dyn_future(t):
    """A fat pointer to `dyn Future` (Box, &mut, ...)."""
    return "dyn core::future::future::Future" in t.name and t.member("vtable") is not None


def add(nodes, node):
    """Append a node, or its children when it is a pure forwarder."""
    if node.get("splice"):
        nodes.extend(node["children"])
    else:
        nodes.append(node)


def symbol_label(name):
    """`<app::Service>::serve::{closure#0}` (a demangled async fn) -> `app::Service::serve`."""
    if name.startswith("<"):
        depth = 0
        for i, ch in enumerate(name):
            depth += 1 if ch == "<" else -1 if ch == ">" and name[i - 1] != "-" else 0
            if depth == 0:
                inner = name[1:i].split(" as ")[0]
                name = strip_generics(inner) + name[i + 1 :]
                break
    name = strip_generics(name)
    return re.sub(r"(::\{(closure|async_fn|async_block)#\d+\})+$", "", name)


def macro_call_line(source, macro, first, last, nth):
    """Line of the nth (0 based) `macro!` call of the function spanning lines first..last of `source`."""
    pattern = re.compile(r"(?<![A-Za-z0-9_])%s!\s*[\(\{\[]" % macro)
    try:
        with open(source, encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
    except OSError:
        return None
    found = []
    for number in range(max(first, 1), min(last, len(lines)) + 1):
        code = lines[number - 1].split("//")[0]
        found += [number] * len(pattern.findall(code))
    return found[nth] if nth < len(found) else None


def line_of(frame):
    """The frame's line. Instructions the compiler made have line 0 (a spinning loop paused on one, seen on
    macOS): they belong to the statement before them, so the last line of the same file in the function."""
    entry = frame.GetLineEntry()
    if entry.GetLine():
        return entry.GetLine()
    target = frame.GetThread().GetProcess().GetTarget()
    start = frame.GetSymbol().GetStartAddress().GetLoadAddress(target)
    pc = frame.GetPC()
    for address in range(pc - 1, max(start, pc - 512) - 1, -1):
        previous = target.ResolveLoadAddress(address).GetLineEntry()
        if previous.GetLine() and str(previous.GetFileSpec()) == str(entry.GetFileSpec()):
            return previous.GetLine()
    return 0


class NoDebugInfo(Exception):
    pass


def is_library(path):
    p = (path or "").replace("\\", "/")
    # by the layout below CARGO_HOME, not its name: it is `~/.cargo` for most people, anything for some
    return "/registry/src/" in p or "/git/checkouts/" in p or p.startswith("/rustc/") or "/lib/rustlib/" in p


def strip_generics(name):
    """`Timeout<app::{async_fn_env#0}>` -> `Timeout`, keeping `{impl#0}` segments."""
    out, depth = [], 0
    for ch in name:
        if ch == "<":
            depth += 1
        elif ch == ">" and depth:
            depth -= 1
        elif not depth:
            out.append(ch)
    return "".join(out).rstrip(":")


# ---------------------------------------------------------------- one module's DWARF

SECTION_NAMES = {
    "info": "debug_info",
    "abbrev": "debug_abbrev",
    "str": "debug_str",
    "line": "debug_line",
    "line_str": "debug_line_str",
    "str_offsets": "debug_str_offs",
    "ranges": "debug_ranges",
    "rnglists": "debug_rnglists",
    "addr": "debug_addr",
}


def walk_sections(section_or_module):
    if isinstance(section_or_module, lldb.SBModule):
        items = [section_or_module.GetSectionAtIndex(i) for i in range(section_or_module.GetNumSections())]
    else:
        items = [section_or_module.GetSubSectionAtIndex(i) for i in range(section_or_module.GetNumSubSections())]
    for s in items:
        yield s
        for sub in walk_sections(s):
            yield sub


def section_bytes(module):
    found = {}
    for s in walk_sections(module):
        name = (s.GetName() or "").lstrip("._")
        for key, want in SECTION_NAMES.items():
            # Mach-O caps section names at 16 characters ("__debug_str_offs")
            if key not in found and (name == want or (key == "str_offsets" and name.startswith("debug_str_off"))):
                data = s.GetSectionData()
                size = data.GetByteSize()
                if size:
                    err = lldb.SBError()
                    raw = data.ReadRawData(err, 0, size)
                    if err.Success():
                        found[key] = bytes(raw)
    return found


def elf_or_macho_sections(path):
    """Sections of a Mach-O dSYM object, read directly (for the dsymutil fallback)."""
    with open(path, "rb") as f:
        raw = f.read()
    found = {}
    if raw[:4] != b"\xcf\xfa\xed\xfe":  # MH_MAGIC_64
        return found
    ncmds = struct.unpack_from("<I", raw, 16)[0]
    pos = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", raw, pos)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", raw, pos + 64)[0]
            sp = pos + 72
            for _ in range(nsects):
                name = raw[sp : sp + 16].split(b"\0")[0].decode().lstrip("_")
                length = struct.unpack_from("<Q", raw, sp + 40)[0]
                offset = struct.unpack_from("<I", raw, sp + 48)[0]
                for key, want in SECTION_NAMES.items():
                    if name == want[:14] or name == want or (key == "str_offsets" and name.startswith("debug_str_off")):
                        found[key] = raw[offset : offset + length]
                sp += 80
        pos += size
    return found


class Module:
    def __init__(self, module):
        path = str(module.GetFileSpec())
        sections = section_bytes(module)
        if "info" not in sections:
            sections = self._from_dsym(path)
        if "info" not in sections:
            raise NoDebugInfo(
                "%s carries no DWARF debug info (the MSVC toolchain writes PDB files: build for "
                "x86_64-pc-windows-gnu to use this view; a release build needs debug = true)" % os.path.basename(path)
            )
        self.dwarf = D.Dwarf(sections)
        self.types = D.Types(self.dwarf)
        self.ranges_data = sections.get("ranges", b"")
        self.rnglists = sections.get("rnglists", b"")
        self.addr_data = sections.get("addr", b"")
        self._ranges = None
        self._functions = {}

    def _from_dsym(self, path):
        """macOS leaves the DWARF in the object files; dsymutil collects it."""
        if sys.platform != "darwin":
            return {}
        base = os.path.basename(path)
        bundle = path + ".dSYM/Contents/Resources/DWARF/" + base
        temp = None
        try:
            if not os.path.exists(bundle) or os.path.getmtime(bundle) < os.path.getmtime(path):
                tool = shutil.which("dsymutil")
                if not tool:
                    return {}
                temp = tempfile.mkdtemp(prefix="xyno-dsym-")
                out = os.path.join(temp, base + ".dSYM")
                subprocess.run([tool, path, "-o", out], check=True, capture_output=True, timeout=120)
                bundle = os.path.join(out, "Contents", "Resources", "DWARF", base)
            return elf_or_macho_sections(bundle)
        except (OSError, subprocess.SubprocessError):
            return {}
        finally:
            if temp:
                shutil.rmtree(temp, ignore_errors=True)

    # address -> unit -> subprogram

    def _cu_ranges(self, cu):
        attrs = self.dwarf.unit_attrs(cu)
        low = attrs.get(0x11)
        high = attrs.get(0x12)
        ranges = attrs.get(0x55)
        out = []
        if ranges is not None:
            base = low or 0
            if cu.version < 5:
                data, pos, size = self.ranges_data, ranges, cu.addr_size
                top = (1 << (8 * size)) - 1
                while pos + 2 * size <= len(data):
                    a = int.from_bytes(data[pos : pos + size], "little")
                    b = int.from_bytes(data[pos + size : pos + 2 * size], "little")
                    pos += 2 * size
                    if a == 0 and b == 0:
                        break
                    if a == top:
                        base = b
                    else:
                        out.append((base + a, base + b))
            else:
                out = None  # not decoded: the unit is scanned if nothing else holds the address
        elif low is not None and high is not None:
            out.append((low, high if high > low else low + high))
        return out

    def function(self, address):
        """Offset of the subprogram DIE that starts at or holds file address `address`."""
        hit = self._functions.get(address)
        if hit is not None:
            return hit
        if self._ranges is None:
            self._ranges = [(cu, self._cu_ranges(cu)) for cu in self.dwarf.cus()]
        first = [cu for cu, r in self._ranges if r and any(a <= address < b for a, b in r)]
        rest = [cu for cu, r in self._ranges if r is None]
        for cu in first + rest:
            off = self._scan(cu, address)
            if off is not None:
                self._functions[address] = off
                return off
        return None

    def _scan(self, cu, address):
        cache = getattr(self, "_scans", None)
        if cache is None:
            cache = self._scans = {}
        table = cache.get(cu.start)
        if table is None:
            table = cache[cu.start] = {}
            pos = cu.die
            dw = self.dwarf
            while pos < cu.end:
                d = dw.die(pos)
                if d is None:
                    pos += 1
                    continue
                if d.tag == D.T_SUBPROGRAM:
                    low = d.get(0x11)
                    if low is not None:
                        table[low] = pos
                pos = d.next
        return table.get(address)

    def variables(self, function):
        """[(name, type offset, tag)] of the parameters and locals of a subprogram."""
        dw = self.dwarf
        out = []

        def walk(d):
            for c in dw.children(d):
                if c.tag in (D.T_FORMAL_PARAMETER, D.T_VARIABLE):
                    name, type_ = c.name, c.get(D.A_TYPE)
                    origin = c.get(D.A_ABSTRACT_ORIGIN)
                    if origin is not None:
                        o = dw.die(origin)
                        name, type_ = name or o.name, type_ or o.get(D.A_TYPE)
                    out.append((name, type_, c.tag))
                elif c.has_children:
                    walk(c)

        walk(dw.die(function))
        return out


def raw_variables(frame, arguments, locals_):
    """The frame's variables without their pretty printers. CodeLLDB loads Rust's: merely asking such a value
    for its type runs them on whatever the memory holds, which took minutes (or never returned) here."""
    out = []
    for v in frame.GetVariables(arguments, locals_, False, True):
        v.SetPreferSyntheticValue(False)
        out.append(v)
    return out


# ---------------------------------------------------------------- the collector


class Collector:
    def __init__(self, debugger):
        self.target = debugger.GetSelectedTarget()
        self.process = self.target.GetProcess()
        self.modules = {}
        self.memory = {}
        self.cells = {}
        self.may_hold = {}
        self.warnings = []
        self.resumed = {}
        self.local_sets = []  # LocalSet values met inside futures: their tasks are not on any stack
        self.hidden_mains = []  # threads parked in block_on whose future the debug info does not locate
        self.impls = {}  # "crate::{impl#0}" -> the type name, learnt from a method's `self`

    # memory and modules

    def read(self, addr, size):
        err = lldb.SBError()
        data = self.process.ReadMemory(addr, size, err) if size else b""
        return data if err.Success() else None

    def module_of(self, sbmodule):
        """(Module, Memory), or (None, the reason) for a module without DWARF (libc, vdso)."""
        key = str(sbmodule.GetFileSpec())
        if key not in self.modules:
            try:
                m = Module(sbmodule)
                self.modules[key] = m
                self.memory[key] = D.Memory(m.types, self.read)
            except NoDebugInfo as e:
                self.modules[key] = None
                self.memory[key] = str(e)
        return self.modules[key], self.memory[key]

    def function_of(self, sbaddr):
        """(Module, Memory, DIE offset) of the function holding the SBAddress, or None."""
        symbol = sbaddr.GetSymbol()
        if not symbol.IsValid():
            return None
        start = symbol.GetStartAddress()
        module, memory = self.module_of(start.GetModule())
        if module is None:
            return None
        off = module.function(start.GetFileAddress())
        return None if off is None else (module, memory, off)

    def load_function(self, pc):
        return self.function_of(self.target.ResolveLoadAddress(pc))

    def u64(self, addr):
        data = self.read(addr, 8)
        if data is None:
            raise D.DwarfError("cannot read 0x%x" % addr)
        return int.from_bytes(data, "little")

    # ------------------------------------------------------------ generic walking

    def seek(self, value, want, depth=12):
        """Breadth first through members, live enum variants and pointers for the first value `want` accepts."""
        queue, seen = [(value, 0)], set()
        while queue:
            v, d = queue.pop(0)
            if (v.addr, v.type.offset) in seen:
                continue
            seen.add((v.addr, v.type.offset))
            if want(v):
                return v
            if d >= depth:
                continue
            t = v.type
            try:
                if t.kind == "pointer":
                    target = v.deref()
                    if target is not None:
                        queue.append((target, d + 1))
                elif t.variants is not None:
                    live = v.variant()
                    if live:
                        queue.append((v.at(live[1]), d + 1))
                elif t.kind in ("struct", "union"):
                    for m in t.members:
                        queue.append((v.at(m), d + 1))
            except D.DwarfError:
                continue
        return None

    def list_heads(self, owned):
        """The `head` fields below an OwnedTasks / LocalOwnedTasks value: (address of the field, Value)."""
        out, seen = [], set()

        def walk(v, depth):
            if depth > 14 or (v.addr, v.type.offset) in seen:
                return
            seen.add((v.addr, v.type.offset))
            t = v.type
            if t.kind == "pointer":
                target = v.deref()
                if target is not None:
                    walk(target, depth + 1)
                return
            if t.variants is not None:
                live = v.variant()
                if live:
                    walk(v.at(live[1]), depth + 1)
                return
            names = [m.name for m in t.members]
            if "data_ptr" in names and "length" in names:  # a boxed slice: the shards
                first = v.member("data_ptr").deref()
                length = min(v.member("length").uint(), 4096)
                for i in range(length if first is not None else 0):
                    walk(D.Value(first.ctx, first.type, first.addr + i * first.type.size), depth + 1)
                return
            for m in t.members:
                if m.name == "head":
                    out.append(v.at(m))
                else:
                    walk(v.at(m), depth + 1)

        walk(owned, 0)
        return out

    # ------------------------------------------------------------ what the frames know

    def scan_threads(self):
        """Returns (owned lists [(kind, Value)], block_on futures, {task header: thread}, threads).
        `self.resumed` gets {future address: (thread, frames inside it)} from the resume functions."""
        owned, mains, polling, threads = {}, {}, {}, []
        for thread in self.process:
            frames = []
            for i in range(thread.GetNumFrames()):
                frames.append(thread.GetFrameAtIndex(i))
            threads.append((thread, frames))
            for index, frame in enumerate(frames):
                name = frame.GetFunctionName() or ""
                for v in raw_variables(frame, True, False):
                    tn = v.GetType().GetName() or ""
                    if tn.startswith("core::pin::Pin<") and "_env#" in tn:
                        address = v.GetChildAtIndex(0).GetValueAsUnsigned()
                        if address:  # later frames are further out: the outermost resume wins
                            self.resumed[address] = (thread.GetIndexID(), index + 1)
                if "tokio" not in name:
                    continue
                wanted = []
                for v in raw_variables(frame, True, True):
                    tn = v.GetType().GetName() or ""
                    if tn.startswith("tokio::runtime::scheduler::Handle *") or tn.startswith(
                        "tokio::runtime::scheduler::multi_thread::worker::Context *"
                    ):
                        wanted.append(("runtime", v))
                    elif tn.startswith("tokio::task::local::LocalSet"):
                        wanted.append(("local", v))
                    elif tn.startswith("core::pin::Pin<") and "_env#" in tn and "block_on" in name:
                        wanted.append(("main", v))
                    elif "NonNull<tokio::runtime::task::core::Header>" in tn and "tokio::runtime::task::raw::poll" in name:
                        wanted.append(("poll", v))
                if not wanted:
                    continue
                for kind, v in wanted:
                    try:
                        self.take(kind, v, frame, thread, index, owned, mains, polling)
                    except (D.DwarfError, KeyError, IndexError) as e:
                        self.warnings.append("%s: %s" % (strip_generics(name), e))
            if not any(t == thread.GetIndexID() for t, _ in mains):
                self.main_from_resume(thread, frames, mains)
                if not any(t == thread.GetIndexID() for t, _ in mains) and any(
                    "::block_on::<" in (f.GetFunctionName() or "") for f in frames
                ):
                    self.hidden_mains.append(thread.GetIndexID())
        return owned, mains, polling, threads

    def main_from_resume(self, thread, frames, mains):
        """An optimized build can leave `block_on` without a location for its pinned future. While that
        future is being polled, the resume function just inside `block_on` still has it as an argument."""
        inside = next((i for i, f in enumerate(frames) if "::block_on" in (f.GetFunctionName() or "")), None)
        if inside is None:
            return
        for index in range(inside - 1, -1, -1):
            frame = frames[index]
            for v in raw_variables(frame, True, False):
                tn = v.GetType().GetName() or ""
                if not (tn.startswith("core::pin::Pin<") and "_env#" in tn):
                    continue
                try:
                    self.take("resume", v, frame, thread, index, {}, mains, {})
                except (D.DwarfError, KeyError, IndexError) as e:
                    self.warnings.append("block_on future: %s" % e)
                if any(t == thread.GetIndexID() for t, _ in mains):
                    return

    def declared_type(self, module, function, v, kind):
        """The DWARF type of the SB variable `v`. An optimized function holds many inlined ones with the same
        variable names (`self`, `handle`), so the name alone does not decide: the type must match too."""
        want, sbtype = v.GetName(), v.GetType().GetName() or ""
        pointer = sbtype.endswith(" *")
        bare = sbtype[:-2] if pointer else sbtype
        for name, type_, _ in module.variables(function):
            if name != want or type_ is None:
                continue
            t = module.types.get(type_)
            if kind in ("main", "resume"):
                if t.name.startswith("Pin<") and t.members:
                    inner = module.types.get(t.members[0].type)
                    if inner.target is not None and module.dwarf.path(inner.target) in sbtype:
                        return type_
                continue
            if pointer != (t.kind == "pointer"):
                continue
            target = t.target if pointer else type_
            if target is not None and module.dwarf.path(target) == bare:
                return type_
        return None

    def take(self, kind, v, frame, thread, index, owned, mains, polling):
        if kind == "poll":
            header = v.GetChildMemberWithName("pointer").GetValueAsUnsigned()
            if header:
                polling.setdefault(header, (thread.GetIndexID(), index))
            return
        found = self.function_of(frame.GetPCAddress())
        if found is None:
            return
        module, memory, function = found
        type_off = self.declared_type(module, function, v, kind)
        if type_off is None:
            return
        t = module.types.get(type_off)
        # a pointer is read from the variable's value, never from its address: an optimized
        # build keeps it in a register, where lldb reports no usable address
        if kind in ("main", "resume"):
            raw = v.GetChildAtIndex(0).GetValueAsUnsigned()
            inner = module.types.get(t.members[0].type)
            if not raw or inner.target is None:
                return
            pinned = memory.value(inner.target, raw)
            if COROUTINE.match(pinned.type.name) and pinned.type.kind == "struct":
                # the same future sits in several `block_on` frames (moved on the way down): the
                # innermost one, met first, holds the pinned copy that is really polled
                # found on a resume frame = being polled right now, and that frame ends its stack
                upto = index + 1 if kind == "resume" else None
                mains.setdefault((thread.GetIndexID(), pinned.type.name), (pinned, thread.GetIndexID(), upto))
            return
        if t.kind == "pointer":
            raw = v.GetValueAsUnsigned()
            if not raw or t.target is None:
                return
            value = memory.value(t.target, raw)
        else:
            address = v.GetLoadAddress()
            if address == lldb.LLDB_INVALID_ADDRESS:
                return
            value = memory.value(type_off, address)
        # a LocalSet is Rc<Context> -> Arc<Shared> -> LocalState away from its tasks
        holder = self.seek(value, lambda x: x.type.member("owned") is not None, 16)
        if holder is not None:
            o = holder.member("owned")
            owned.setdefault(o.addr, (kind, o))

    # ------------------------------------------------------------ tasks

    def pointee_of_option(self, option):
        """The type offset of T in an `Option<NonNull<T>>` value (niche encoded: the raw word is the pointer)."""
        types = option.ctx.types
        for _, member in option.type.variants or []:
            if member.name != "Some":
                continue
            some = types.get(member.type)
            nonnull = types.get(some.members[0].type)
            pointer = nonnull.member("pointer")
            if pointer is not None:
                return types.get(pointer.type).target
        raise D.DwarfError("unknown list node layout: " + option.type.name)

    def tasks_of(self, owned):
        """Every task header of one owned list, as (address, header Value)."""
        for head in self.list_heads(owned):
            address = self.u64(head.addr)
            header_type = self.pointee_of_option(head)
            count = 0
            while address and count < 100000:
                header = D.Value(head.ctx, head.ctx.types.get(header_type), address)
                task = self.task(header)
                yield task
                address = task["next"]
                count += 1

    def cell(self, poll, module_memory):
        """The Cell<T, S> type behind a task vtable's `poll` function."""
        if poll not in self.cells:
            found = self.load_function(poll)
            if found is None:
                raise D.DwarfError("no debug info for the task's poll function at 0x%x" % poll)
            module, memory, function = found
            cell = None
            for _, type_, _ in module.variables(function):
                t = module.types.get(type_) if type_ is not None else None
                if t is not None and t.name.startswith("Harness<"):
                    pointer = module.types.get(t.member("cell").type).member("pointer")
                    cell = module.types.get(module.types.get(pointer.type).target)
                    break
            if cell is None:
                raise D.DwarfError("the task's cell type is not in the debug info")
            self.cells[poll] = (memory, cell)
        return self.cells[poll]

    def task(self, header):
        vtable = header.member("vtable").deref()
        poll = vtable.member("poll").uint(8)
        memory, cell_type = self.cell(poll, header.ctx)
        cell = D.Value(memory, cell_type, header.addr)
        trailer = cell.member("trailer")
        link = self.seek(trailer, lambda x: x.type.member("next") is not None, 6)
        nxt = self.u64(link.addr + link.type.member("next").offset)
        state = self.u64(header.addr + header.type.member("state").offset)
        task_id = self.u64(header.addr + vtable.member("id_offset").uint())
        return {"header": header.addr, "id": task_id, "bits": state, "next": nxt, "cell": cell}

    def future_of_task(self, cell):
        """The future Value of a task, or a string saying why there is none."""
        core = cell.member("core")
        stage = self.seek(
            core.member("stage"),
            lambda x: x.type.variants is not None and any(m.name == "Running" for _, m in x.type.variants),
            8,
        )
        if stage is None:
            return "unknown task layout"
        live = stage.variant()
        if live is None or live[1].name != "Running":
            return "finished" if live and live[1].name == "Finished" else "output taken"
        running = stage.at(live[1])
        return running.at(running.type.members[0])

    # ------------------------------------------------------------ futures

    def path(self, value):
        for key, memory in self.memory.items():
            if memory is value.ctx:
                return self.modules[key].dwarf.path(value.type.offset)
        return value.type.name

    def display_name(self, value):
        path = self.path(value)
        kind = COROUTINE.match(value.type.name)
        if not kind:
            return strip_generics(path)
        parts = strip_generics(path).split("::")[:-1]
        label = ""
        if kind.group(1) == "async_block":
            label = " {async block}"
        elif kind.group(1) == "async_closure":
            label = " {async closure}"
        # an enclosing coroutine shows up as "{async_fn#0}": the function itself is the segment before it
        parts = [p for p in parts if not re.match(r"\{(async_fn|async_block|async_closure|closure)#\d+\}", p)]
        at = next((i for i, p in enumerate(parts) if p.startswith("{impl#")), None)
        if at is not None:
            key = "::".join(parts[: at + 1])
            owner = self.impls.get(key) or self.self_type(value)
            if owner is None:
                del parts[at]
            else:
                self.impls[key] = owner
                parts = [owner] + parts[at + 1 :]
        return "::".join(parts) + label

    def self_type(self, value):
        """The impl type of a method's future, from the `self` it captured."""
        structs = [value]
        if value.type.variants is not None:
            structs += [value.at(m) for _, m in value.type.variants]
        for s in structs:
            m = s.type.member("self")
            if m is not None:
                name = s.ctx.types.get(m.type).name
                owner = strip_generics(name.lstrip("&").replace("mut ", "").strip()).split("::")[-1]
                return None if not owner or owner.startswith("{") else owner  # a closure's impl has no name
        return None

    def holds_future(self, ctx, type_offset):
        """Could a value of this type contain a compiler future or a boxed one? (decides which pointers to
        follow). Searched breadth first to a fixed depth with its own visited set, so the answer for a type
        does not depend on what was asked before."""
        key = (id(ctx), type_offset)
        if key not in self.may_hold:
            queue, seen, result = [(type_offset, 0)], set(), False
            while queue and not result:
                offset, depth = queue.pop(0)
                if offset is None or offset in seen:
                    continue
                seen.add(offset)
                t = ctx.types.get(offset)
                if (COROUTINE.match(t.name) and t.kind == "struct") or t.name.startswith(
                    ("JoinHandle<", "FuturesUnordered<")
                ):
                    result = True
                elif "dyn core::future::future::Future" in t.name:
                    result = True
                elif depth < 24:
                    if t.kind == "pointer":
                        queue.append((t.target, depth + 1))
                    elif t.kind in ("struct", "union"):
                        members = list(t.members) + [m for _, m in (t.variants or [])]
                        queue += [(m.type, depth + 1) for m in members]
            self.may_hold[key] = result
        return self.may_hold[key]

    def dyn_future(self, value):
        """The concrete future behind `dyn Future`: its `poll` (vtable slot 3) takes `Pin<&mut Concrete>`."""
        vtable = value.member("vtable").uint(8)
        data = value.member("pointer").uint(8)
        if not vtable or not data:
            return None
        found = self.load_function(self.u64(vtable + 3 * 8))
        if found is None:
            return None
        module, memory, function = found
        for _, type_, tag in module.variables(function):
            if tag == D.T_FORMAL_PARAMETER and type_ is not None:
                pin = module.types.get(type_)
                if not pin.name.startswith("Pin<"):
                    break
                inner = pin.members[0]
                pointer = module.types.get(inner.type)
                if pointer.kind == "pointer":
                    return memory.value(pointer.target, data)
                break
        return None

    def future(self, value, depth=0):
        """A node {kind, name, state, file, line, locals, children} of one future."""
        t = value.type
        if depth > 40:
            return {"kind": "future", "name": "...", "children": []}
        if COROUTINE.match(t.name) and t.kind == "struct" and t.variants is not None:
            return self.coroutine(value, depth)
        if t.kind == "pointer":
            target = value.deref()
            if target is not None:
                return self.future(target, depth + 1)
        if is_dyn_future(t):
            real = self.dyn_future(value)
            if real is not None:
                return self.future(real, depth + 1)
            poll = self.read(value.member("vtable").uint(8) + 3 * 8, 8)
            symbol = self.target.ResolveLoadAddress(int.from_bytes(poll or b"", "little")).GetSymbol()
            name = symbol_label(symbol.GetName() or "") if symbol.IsValid() else ""
            return {"kind": "future", "name": name[:-6] if name.endswith("::poll") else "dyn Future", "children": []}
        if t.name.startswith("JoinHandle<"):
            raw = self.seek(value, lambda x: x.type.kind == "pointer" and "Header" in x.type.name, 6)
            node = {"kind": "join", "name": "JoinHandle", "children": []}
            if raw is not None:
                node["waits_on_header"] = raw.uint()
            return node
        if t.name.startswith("FuturesUnordered<"):
            return {"kind": "future", "name": "FuturesUnordered", "children": self.unordered(value, depth)}
        if t.name.startswith(WRAPPERS) and len(t.members) == 1:
            return self.future(value.at(t.members[0]), depth + 1)
        node = {"kind": "future", "name": strip_generics(self.path(value)), "children": []}
        node["children"] = self.nested(value, depth, set())
        if t.name.startswith("PollFn<"):
            node["splice"] = True
        elif len(node["children"]) == 1 and t.name.startswith(ADAPTERS):
            return node["children"][0]
        return node

    def nested(self, value, depth, seen, level=0):
        """The futures held somewhere inside a combinator."""
        if level > 32 or len(seen) > 4000 or (value.addr, value.type.offset) in seen:
            return []
        seen.add((value.addr, value.type.offset))
        t = value.type
        out = []
        try:
            if t.kind == "pointer":
                if t.target is not None and self.holds_future(value.ctx, t.target):
                    target = value.deref()
                    if target is not None:
                        out += self.child(target, depth, seen, level)
            elif t.variants is not None:
                live = value.variant()
                if live:
                    out += self.nested(value.at(live[1]), depth, seen, level + 1)
            elif t.kind == "array":
                for element in value.elements(64):
                    out += self.child(element, depth, seen, level)
            elif t.kind == "struct":
                names = [m.name for m in t.members]
                if "data_ptr" in names and "length" in names:  # Box<[MaybeDone<F>]> of join_all
                    first = value.member("data_ptr").deref()
                    if first is not None and self.holds_future(value.ctx, first.type.offset):
                        for i in range(min(value.member("length").uint(), 64)):
                            element = D.Value(first.ctx, first.type, first.addr + i * first.type.size)
                            out += self.child(element, depth, seen, level)
                    return out
                for m in t.members:
                    if m.name in ("__futures", "futures", "_ref__futures"):  # join! / select!
                        out += self.branches(value.at(m), depth, seen)
                    elif m.type is not None:
                        # a value held in place is part of this future: always looked into. Only
                        # pointers are gated (see above), so shared runtime state is not wandered into.
                        out += self.child(value.at(m), depth, seen, level)
        except D.DwarfError as e:
            self.warnings.append(str(e))
        return out

    def child(self, value, depth, seen, level):
        t = value.type
        self.note_local_set(value)
        if (COROUTINE.match(t.name) and t.kind == "struct") or is_dyn_future(t) or t.name.startswith(
            ("JoinHandle<", "FuturesUnordered<")
        ):
            out = []
            add(out, self.future(value, depth + 1))
            return out
        return self.nested(value, depth, seen, level + 1)

    def note_local_set(self, value):
        """A future that owns or borrows a `LocalSet` names tasks no frame shows while its thread is parked."""
        t = value.type
        try:
            if t.kind == "pointer" and t.target is not None and t.name.endswith("LocalSet"):
                value = value.deref()
                if value is None:
                    return
                t = value.type
            if t.kind == "struct" and t.name == "LocalSet":
                self.local_sets.append(value)
        except D.DwarfError:
            pass

    def branches(self, value, depth, seen):
        """The futures tuple of `join!` / `select!`: every element is a future, compiler made or not."""
        for _ in range(3):
            if value.type.kind != "pointer":
                break
            value = value.deref()
            if value is None:
                return []
        out = []
        for m in value.type.members:
            element = value.at(m)
            if element.type.name.startswith("MaybeDone<"):
                live = element.variant()
                if not live or live[1].name != "Future":
                    continue
                payload = element.at(live[1])
                element = payload.at(payload.type.members[0])
            add(out, self.future(element, depth + 1))
        return out

    def unordered(self, value, depth):
        """FuturesUnordered keeps its futures in a linked list of its own tasks."""
        out = []
        head = value.member("head_all")
        if head is None:
            return out
        pointer = self.seek(head, lambda x: x.type.kind == "pointer", 4)
        node = pointer.deref() if pointer is not None else None
        while node is not None and len(out) < 200:
            slot = node.member("future")
            if slot is not None:
                option = self.seek(slot, lambda x: x.type.variants is not None, 3)
                live = option.variant() if option is not None else None
                if live and live[1].name == "Some":
                    some = option.at(live[1])
                    add(out, self.future(some.at(some.type.members[0]), depth + 1))
            nxt = node.member("next_all")
            pointer = self.seek(nxt, lambda x: x.type.kind == "pointer", 4) if nxt is not None else None
            node = pointer.deref() if pointer is not None else None
        out.reverse()  # newest first in the list, pushed order for the reader
        return out

    def coroutine(self, value, depth):
        node = {"kind": "async", "name": self.display_name(value), "locals": [], "children": []}
        live = value.variant()
        if live is None:
            node["state"] = "unknown state"
            return node
        member = live[1]
        point = value.at(member)
        state = point.type.name
        node["file"], node["line"] = member.file, member.line
        if state == "Unresumed":
            node["state"] = "not started"
        elif state == "Returned":
            node["state"] = "returned"
        elif state == "Panicked":
            node["state"] = "panicked"
        else:
            node["state"] = "await"
        if node["state"] == "await":
            self.macro_line(node, value, member)
        done = set()
        for m in point.type.members + value.type.members:
            self.note_local_set((point if m in point.type.members else value).at(m))
            if m.name == "__awaitee":
                add(node["children"], self.future(point.at(m), depth + 1))
            elif not m.artificial and m.name and not m.name.startswith("__") and m.name not in done:
                done.add(m.name)
                holder = point if m in point.type.members else value
                try:
                    node["locals"].append({"name": m.name, "value": self.render(holder.at(m))})
                except D.DwarfError:
                    pass
        if node.get("macro"):  # `select!`'s own bookkeeping is not a variable of the program
            node["locals"] = [v for v in node["locals"] if v["name"] not in ("disabled", "futures")]
        return node

    def macro_line(self, node, value, member):
        """An `.await` written by `select!` / `join!` carries a line inside the macro: show the call instead."""
        macro = os.path.splitext(os.path.basename(member.file or ""))[0]
        if macro not in AWAITING_MACROS or not is_library(member.file):
            return
        lines = {}
        for _, m in value.type.variants:
            name = value.ctx.types.get(m.type).name
            lines[name] = m
        start, end = lines.get("Unresumed"), lines.get("Returned")
        if start is None or end is None:
            return
        here = value.ctx.types.get(member.type).name
        same = sorted(
            (n for n, m in lines.items() if n.startswith("Suspend") and m.file == member.file),
            key=lambda n: int(n[7:]),
        )
        line = macro_call_line(start.file, macro, start.line, end.line, same.index(here))
        if line is not None:
            node["file"], node["line"], node["macro"] = start.file, line, macro + "!"

    def render(self, v, depth=0):
        """A short text for a captured variable: scalars and strings by value, the rest by type."""
        t = v.type
        name = strip_generics(t.name)
        if t.kind == "base":
            if t.size == 0:
                return "()"
            raw = v.ctx.read(v.addr, t.size)
            if t.encoding == 2:
                return "true" if raw[0] else "false"
            if t.encoding == 4:
                return "%g" % struct.unpack("<f" if t.size == 4 else "<d", raw)[0]
            if t.encoding == 0x10:
                return repr(chr(int.from_bytes(raw, "little")))
            return str(int.from_bytes(raw, "little", signed=t.encoding in (5, 6)))
        if t.kind == "enum":
            return t.enumerators.get(v.uint(), name)
        names = [m.name for m in t.members]
        if t.name in ("&str", "&mut str") and "data_ptr" in names:
            return self.text(v.member("data_ptr").uint(8), v.member("length").uint())
        if t.name == "String":
            vec = v.member("vec")
            pointer = self.seek(vec.member("buf"), lambda x: x.type.kind == "pointer", 6)
            return self.text(pointer.uint(), vec.member("len").uint())
        if t.kind == "pointer" and t.name.startswith("&") and depth < 2:
            target = v.deref()
            return "&" + self.render(target, depth + 1) if target is not None else "null"
        return t.name.split("<")[0].split("::")[-1] or name

    def text(self, address, length):
        data = self.read(address, min(length, 48)) if length else b""
        if data is None:
            return "?"
        out = json.dumps(data.decode("utf-8", "replace"), ensure_ascii=False)
        return out + ("..." if length > 48 else "")

    # ------------------------------------------------------------ assembly

    def stack(self, frames, upto):
        """The user code frames of a thread above (inside of) frame `upto`."""
        out = []
        for frame in frames[:upto]:
            entry = frame.GetLineEntry()
            path = str(entry.GetFileSpec()) if entry.IsValid() else ""
            if not path or is_library(path):
                continue
            name = symbol_label(frame.GetFunctionName() or "?")
            out.append({"name": name, "file": path, "line": line_of(frame)})
        return out

    def mark_running(self, item):
        """A state machine records its suspend points only: while it is polled, the recorded point (and the
        awaitee below it) is the previous one. The thread's stack is the truth; the tree keeps the name."""
        tree = item["tree"]
        if tree.get("kind") == "async":
            item["tree"] = {"kind": "async", "name": tree["name"], "state": "running", "children": [], "locals": []}

    def running_main(self, threads, thread_id, future):
        """Is the block_on future being polled: does a frame of its thread resume it?"""
        want = self.path(future)
        for thread, frames in threads:
            if thread.GetIndexID() != thread_id:
                continue
            for i, frame in enumerate(frames):
                found = self.function_of(frame.GetPCAddress())
                if found is None:
                    continue
                module, _, function = found
                for _, type_, tag in module.variables(function):
                    if tag != D.T_FORMAL_PARAMETER or type_ is None:
                        continue
                    pin = module.types.get(type_)
                    if pin.name.startswith("Pin<") and pin.members:
                        pointer = module.types.get(pin.members[0].type)
                        if pointer.kind == "pointer" and module.dwarf.path(pointer.target) == want:
                            return thread, frames, i + 1
                    break
        return None

    def describe(self, task, kind, polling, by_thread):
        """The listing entry of one task of an owned list."""
        item = {"id": task["id"], "kind": "local" if kind == "local" else "spawned"}
        bits = task["bits"]
        if bits & RUNNING:
            item["state"] = "running"
        elif bits & COMPLETE:
            item["state"] = "finished"
        elif bits & NOTIFIED:
            item["state"] = "scheduled"
        else:
            item["state"] = "waiting"
        if bits & CANCELLED:
            item["cancelled"] = True
        future = None
        try:
            future = self.future_of_task(task["cell"])
            if isinstance(future, str):
                item["tree"] = {"kind": "future", "name": future, "children": []}
                future = None
            else:
                item["tree"] = self.future(future)
        except (D.DwarfError, KeyError, IndexError, AttributeError) as e:
            item["tree"] = {"kind": "future", "name": "cannot decode: %s" % e, "children": []}
        # raw::poll names the task; where an optimized build lost that, the resume frame that holds
        # this very future does
        where = polling.get(task["header"]) or (None if future is None else self.resumed.get(future.addr))
        if where is not None and item["state"] == "running":
            thread, frames = by_thread[where[0]]
            item["thread"] = where[0]
            item["thread_name"] = thread.GetName()
            item["stack"] = self.stack(frames, where[1])
        if item["state"] == "running":
            self.mark_running(item)
        return item

    def collect(self):
        if not self.process.IsValid() or self.process.GetState() != lldb.eStateStopped:
            return {"ok": False, "error": "the program is not stopped"}
        owned, mains, polling, threads = self.scan_threads()
        if not owned and not mains:
            module, reason = self.module_of(self.target.FindModule(self.target.GetExecutable()))
            if module is None:
                return {"ok": False, "error": reason}
            return {
                "ok": False,
                "error": "no tokio runtime found in any thread (is the program built on tokio, with debug info, "
                "and past the start of its runtime?)",
                "warnings": self.warnings[:20],
            }
        by_thread = {t.GetIndexID(): (t, f) for t, f in threads}
        tasks, headers = [], {}
        # the block_on futures first: decoding them can reveal LocalSets
        for future, thread_id, upto in mains.values():
            item = {"kind": "block_on", "state": "waiting"}
            try:
                item["tree"] = self.future(future)
                if upto is None:
                    running = self.running_main(threads, thread_id, future)
                else:
                    running = by_thread[thread_id] + (upto,)
            except (D.DwarfError, KeyError, IndexError, AttributeError) as e:
                item["tree"] = {"kind": "future", "name": "cannot decode: %s" % e, "children": []}
                running = None
            if running is not None:
                thread, frames, upto = running
                item["state"] = "running"
                item["thread"] = thread.GetIndexID()
                item["thread_name"] = thread.GetName()
                item["stack"] = self.stack(frames, upto)
                self.mark_running(item)
            tasks.append(item)
        for thread_id in self.hidden_mains:
            tasks.append(
                {
                    "kind": "block_on",
                    "state": "waiting",
                    "thread": thread_id,
                    "tree": {
                        "kind": "future",
                        "name": "await chain unavailable: an optimized build keeps no location for this future",
                        "children": [],
                    },
                }
            )
        pending = list(owned.items())
        while pending:
            address, (kind, value) = pending.pop(0)
            try:
                for task in self.tasks_of(value):
                    headers[task["header"]] = task["id"]
                    tasks.append(self.describe(task, kind, polling, by_thread))
            except (D.DwarfError, KeyError, IndexError, AttributeError) as e:
                self.warnings.append("task list at 0x%x: %s" % (address, e))
            while not pending and self.local_sets:
                holder = self.seek(self.local_sets.pop(), lambda x: x.type.member("owned") is not None, 16)
                if holder is not None:
                    o = holder.member("owned")
                    if o.addr not in owned:
                        owned[o.addr] = ("local", o)
                        pending.append((o.addr, owned[o.addr]))

        def resolve(node):
            header = node.pop("waits_on_header", None)
            if header is not None:
                node["waits_on"] = headers.get(header)
            for child in node.get("children", []):
                resolve(child)

        for item in tasks:
            resolve(item["tree"])
        order = {"block_on": 0, "spawned": 1, "local": 2}
        tasks.sort(key=lambda i: (i["state"] != "running", order[i["kind"]], i.get("id", 0)))
        current = self.process.GetSelectedThread().GetIndexID()
        return {"ok": True, "tasks": tasks, "current_thread": current, "warnings": self.warnings[:20]}


# ---------------------------------------------------------------- the command


def text_lines(result):
    if not result["ok"]:
        return ["xyno-async: " + result["error"]]
    out = ["%d tokio tasks" % len(result["tasks"])]

    def node_lines(node, indent):
        where = ""
        if node.get("line"):
            where = "  %s:%s" % (node.get("file"), node["line"])
        state = node.get("state")
        extra = "" if state in (None, "await") else "  (%s)" % state
        if node.get("waits_on") is not None:
            extra = "  -> task %d" % node["waits_on"]
        if node.get("macro"):
            extra = "  [%s]" % node["macro"] + extra
        out.append("  " * indent + node["name"] + extra + where)
        for child in node["children"]:
            node_lines(child, indent + 1)

    for task in result["tasks"]:
        head = "task %s" % task["id"] if "id" in task else "block_on"
        if task.get("thread"):
            head += " on thread %d" % task["thread"]
        out.append("%s: %s (%s)" % (head, task["state"], task["kind"]))
        for frame in task.get("stack", []):
            out.append("    at %s  %s:%d" % (frame["name"], frame["file"], frame["line"]))
        node_lines(task["tree"], 2)
    return out


def command(debugger, args, result, internal_dict):
    options = shlex.split(args or "")
    out = options[options.index("--out") + 1] if "--out" in options[:-1] else None
    want_json = "--json" in options
    try:
        data = Collector(debugger).collect()
    except NoDebugInfo as e:
        data = {"ok": False, "error": str(e)}
    except Exception as e:  # a layout this script does not know must say so, not die silently
        import traceback

        data = {"ok": False, "error": "%s: %s" % (type(e).__name__, e), "trace": traceback.format_exc()}
    if out is not None:
        with open(out, "w", encoding="utf-8") as f:
            f.write(MARKER + json.dumps(data, separators=(",", ":")) + "\n")
    elif want_json:
        result.AppendMessage(MARKER + json.dumps(data, separators=(",", ":")))
    else:
        lines = text_lines(data)
        if "--verbose" in options:
            lines += ["warning: " + w for w in data.get("warnings", [])] + [data.get("trace", "")]
        result.AppendMessage("\n".join(lines))


def __lldb_init_module(debugger, internal_dict):
    debugger.HandleCommand("command script add -o -f %s.command xyno-async" % __name__)
