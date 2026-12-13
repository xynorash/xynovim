"""CodeLLDB on an MSVC (PDB) build: a name that is not there must be an error, not a hang.

CodeLLDB evaluates every name of a simple expression (hover, watch, the debug console) with `nat_eval`:
the frame's variables, then globals, statics, registers and constants, and for a name found nowhere lldb's
expression evaluator. With PDB debug information that last step never returns (seen on windows-latest with
codelldb 1.12.3 / lldb 22: more than 240 s, its own 5 s timeout ignored), and the adapter answers no other
request after it: one misspelled watch ends the debug session. Imported as an initCommand (plugins/dap.lua);
for DWARF builds (the gnu toolchain) nothing changes.
"""

import re

import lldb

_NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(::[A-Za-z_][A-Za-z0-9_]*)*$")


def _found(sbframe, name):
    value = sbframe.FindVariable(name)
    if value.IsValid():
        return True
    for kind in (
        lldb.eValueTypeVariableGlobal,
        lldb.eValueTypeVariableStatic,
        lldb.eValueTypeRegister,
        lldb.eValueTypeConstResult,
    ):
        if sbframe.FindValue(name, kind).IsValid():
            return True
    return False


def guard(nat_eval):
    def guarded(sbframe, expr):
        triple = sbframe.GetThread().GetProcess().GetTarget().GetTriple() or ""
        if "msvc" in triple and _NAME.match(expr) and not _found(sbframe, expr):
            raise Exception("no variable named '%s' in this frame" % expr)
        return nat_eval(sbframe, expr)

    guarded.xyno_guarded = True
    return guarded


def __lldb_init_module(debugger, internal_dict):
    import codelldb.interface as interface

    nat_eval = getattr(interface, "nat_eval", None)
    if nat_eval is not None and not getattr(nat_eval, "xyno_guarded", False):
        interface.nat_eval = guard(nat_eval)
