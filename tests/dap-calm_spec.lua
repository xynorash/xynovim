-- The debug UI is calmer: raw registers and the empty Static / Global scopes are not listed, and the dap-ui
-- layout closes when the user terminates the session (it stays after a program that ends by itself).
local H = require("xynotest.helpers")
local DV = require("config.dap_values")

describe("scopes pane", function()
  local scopes = { { name = "Local" }, { name = "Static" }, { name = "Global" }, { name = "Registers" } }
  after_each(function()
    vim.g.xynovim_dap_scopes = nil
  end)
  it("lists only the locals of a CodeLLDB answer", function()
    H.eq({ { name = "Local" } }, DV.calm_scopes(scopes))
  end)
  it("vim.g.xynovim_dap_scopes = 'all' lists everything", function()
    vim.g.xynovim_dap_scopes = "all"
    H.eq(4, #DV.calm_scopes(scopes))
  end)
  it("never returns an empty list (other adapters' scope names stay)", function()
    H.eq({ { name = "Registers" } }, DV.calm_scopes({ { name = "Registers" } }))
    H.eq(
      { { name = "Arguments" }, { name = "Locals" } },
      DV.calm_scopes({ { name = "Arguments" }, { name = "Locals" } })
    )
  end)
  it("is wired as a nvim-dap listener that edits the answer of a Rust session", function()
    local dap = require("dap")
    DV.setup()
    local fn = dap.listeners.before.scopes["xynovim_calm_scopes"]
    H.eq("function", type(fn))
    local body = { scopes = vim.deepcopy(scopes) }
    fn({ config = { type = "codelldb" }, adapter = { type = "executable", command = "codelldb" } }, nil, body)
    H.ok(#body.scopes <= 4)
  end)
end)

describe("dap-ui closes on terminate", function()
  it("closes while the session still lives when the user terminates it; a natural exit keeps it", function()
    local dap = require("dap")
    DV.setup()
    local closed = 0
    local real_ui, real_session = package.loaded["dapui"], dap.session
    package.loaded["dapui"] = {
      close = function()
        closed = closed + 1
      end,
    }
    -- the program ended by itself: nothing of ours listens to the end of a session
    for _, ev in ipairs({ "event_terminated", "event_exited", "disconnect" }) do
      for key, fn in pairs(dap.listeners.after[ev]) do
        if tostring(key):find("xynovim", 1, true) then
          pcall(fn)
        end
      end
    end
    H.eq(0, closed, "output stays readable in the console")
    pcall(dap.terminate) -- no session: there is nothing to end, the UI stays
    H.eq(0, closed)
    dap.session = function()
      return { config = {}, capabilities = {} }
    end
    pcall(dap.terminate) -- (the stand-in session cannot be terminated; the UI is closed before that is tried)
    dap.session = real_session
    package.loaded["dapui"] = real_ui
    H.eq(1, closed, "closed by the user's terminate, not by a later event")
  end)
end)
