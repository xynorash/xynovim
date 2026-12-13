-- Harness proof: the full config starts clean in a headless nvim.
local H = require("xynotest.helpers")

describe("startup", function()
  it("prints no messages", function()
    H.eq("", vim.trim(H.messages()))
  end)

  it("sets no error message", function()
    H.eq("", vim.v.errmsg)
  end)

  it("uses the island-dark colourscheme on a dark background", function()
    H.eq("island-dark", vim.g.colors_name)
    H.eq("dark", vim.o.background)
  end)

  it("loaded lazy.nvim with the plugin set", function()
    local stats = require("lazy").stats()
    H.ok(stats.count > 50, "plugin count " .. stats.count)
  end)

  it("has no spec notifications from lazy.nvim", function()
    H.eq({}, require("lazy.core.config").spec.notifs)
  end)

  it("opens a buffer and fires VeryLazy without messages", function()
    H.clear_messages()
    H.open(H.fixture("standalone.rs"))
    H.eq("rust", vim.bo.filetype)
    -- rustaceanvim's own notice for a lone .rs file (no Cargo.toml above it): whether it arrives inside the
    -- window is a matter of timing (seen on the Windows runner, and once on Linux with Neovim 0.13)
    local msgs = vim.trim(
      (
        H.messages():gsub(
          "rustaceanvim:%s*No project root found%.%s*Starting rust%-analyzer client in detached/standalone mode[^\n]*",
          ""
        )
      )
    )
    H.eq("", msgs)
  end)
end)
