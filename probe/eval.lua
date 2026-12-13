local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("evaluate", function()
  local dir = M.fixture()
  local dap = M.dap(true)
  local s = M.run(dap, dir)
  local f = dir .. "/probe.py"
  vim.fn.writefile(vim.split([[
import lldb, time
def cmd(debugger, args, result, d):
    frame = debugger.GetSelectedTarget().GetProcess().GetSelectedThread().GetSelectedFrame()
    out = open(args.strip(), "w")
    def t(label, fn):
        t0 = time.time()
        try:
            v = fn()
            r = "%s valid=%s err=%s" % (v.GetName(), v.IsValid(), v.GetError().GetCString())
        except Exception as e:
            r = repr(e)
        out.write("PROBE lldb %s %.2fs %s\n" % (label, time.time() - t0, r))
        out.flush()
    out.write("PROBE frame %s vars=%s\n" % (frame.GetFunctionName(), [v.GetName() for v in frame.GetVariables(True, True, False, True)]))
    t("FindVariable", lambda: frame.FindVariable("nosuchname"))
    t("FindValue global", lambda: frame.FindValue("nosuchname", lldb.eValueTypeVariableGlobal))
    t("FindValue static", lambda: frame.FindValue("nosuchname", lldb.eValueTypeVariableStatic))
    t("FindValue register", lambda: frame.FindValue("nosuchname", lldb.eValueTypeRegister))
    t("FindValue const", lambda: frame.FindValue("nosuchname", lldb.eValueTypeConstResult))
    t("VariablePath", lambda: frame.GetValueForVariablePath("nosuchname"))
    opts = lldb.SBExpressionOptions()
    opts.SetTimeoutInMicroSeconds(5000000)
    t("EvaluateExpression", lambda: frame.EvaluateExpression("nosuchname", opts))
    out.close()
def __lldb_init_module(debugger, d):
    debugger.HandleCommand("command script add -o -f %s.cmd xyno-probe" % __name__)
]], "\n"), f)
  local frame = s.current_frame.id
  M.req(s, "evaluate", { expression = '`command script import "' .. f:gsub("\\", "/") .. '"', context = "repl" })
  local out = (dir .. "/out.txt"):gsub("\\", "/")
  M.req(s, "evaluate", { expression = "`xyno-probe " .. out, context = "repl", frameId = frame }, 240000)
  for _, l in ipairs(vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}) do
    io.stdout:write(l .. "\n")
  end
  M.req(s, "evaluate", { expression = "owned", context = "hover", frameId = frame }, 20000)
  M.req(s, "evaluate", { expression = "/nat nosuchname", context = "hover", frameId = frame }, 120000)
  M.req(s, "evaluate", { expression = "owned", context = "hover", frameId = frame }, 20000)
  M.finish(dap)
end)
