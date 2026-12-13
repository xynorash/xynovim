local M = dofile(vim.env.PROBE_DIR .. "/common.lua")
it("evaluate unknown names with the guard", function()
  local dir = M.fixture()
  local dap = M.dap(false)
  local s = M.run(dap, dir)
  local frame = s.current_frame.id
  for _, e in ipairs({ "nosuchname", "no_such.field", "owned", "&owned", "v", "v[1]", "long", "shape" }) do
    local body = M.req(s, "evaluate", { expression = e, context = "hover", frameId = frame }, 30000)
    M.OUT("eval", e, body and body.type or "", body and body.result and body.result:sub(1, 60) or "")
  end
  for _, sc in ipairs(M.req(s, "scopes", { frameId = frame }).scopes) do
    if sc.name:find("Local") then
      local vars = M.req(s, "variables", { variablesReference = sc.variablesReference }).variables
      for _, v in ipairs(vars) do
        M.OUT("var", v.name, "type=" .. tostring(v.type))
      end
    end
  end
  M.finish(dap)
end)
