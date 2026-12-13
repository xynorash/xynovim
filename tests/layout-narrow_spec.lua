-- Side panels at a Ghostty-default ~93 columns: the neotest summary (48 columns) plus the dap-ui sidebar
-- (40..60) left ~30 columns for the code. Below 120 columns the summary is a float and dap-ui is one bottom strip.
local H = require("xynotest.helpers")
local narrow = require("config.narrow")

local function with_columns(cols, fn)
  local old = vim.o.columns
  vim.o.columns = cols
  local ok, err = pcall(fn)
  vim.o.columns = old
  assert(ok, err)
end

local function code_width_after(open)
  vim.cmd("only | enew!")
  local code = vim.api.nvim_get_current_win()
  open()
  return vim.api.nvim_win_get_width(code)
end

describe("neotest summary", function()
  it("is a float at 93 columns: the code window keeps its width", function()
    with_columns(93, function()
      H.ok(narrow.is_narrow())
      local w = code_width_after(function()
        local win = narrow.summary_open()
        H.eq("editor", vim.api.nvim_win_get_config(win).relative)
      end)
      H.ok(w >= 90, "code window is " .. w .. " columns")
    end)
  end)

  it("is the 48-column split on a wide window", function()
    with_columns(200, function()
      H.not_ok(narrow.is_narrow())
      local w = code_width_after(function()
        local win = narrow.summary_open()
        H.eq("", vim.api.nvim_win_get_config(win).relative)
        H.eq(48, vim.api.nvim_win_get_width(win))
      end)
      H.ok(w >= 140, "code window is " .. w)
    end)
  end)

  it("the float closes when the cursor leaves it", function()
    with_columns(93, function()
      vim.cmd("only | enew!")
      local code = vim.api.nvim_get_current_win()
      local win = narrow.summary_open()
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_set_current_win(code)
      H.wait_for(function()
        return not vim.api.nvim_win_is_valid(win)
      end, 2000, "the summary float stayed open")
    end)
  end)

  it("q closes the float", function()
    with_columns(93, function()
      vim.cmd("only | enew!")
      local win = narrow.summary_open()
      vim.api.nvim_set_current_win(win)
      H.wait_for(function()
        return vim.fn.maparg("q", "n", false, true).desc == "Close the test summary float"
      end, 2000, "q is not mapped")
      H.feed("q")
      H.wait_for(function()
        return not vim.api.nvim_win_is_valid(win)
      end, 2000, "q did not close the float")
    end)
  end)

  it("neotest is configured to use it", function()
    local spec = dofile(H.repo .. "/lua/plugins/neotest.lua")[1]
    H.eq("function", type(spec.opts.summary.open))
  end)
end)

describe("dap-ui layouts", function()
  it("one bottom strip below 120 columns, sidebar plus strip above", function()
    with_columns(93, function()
      local l = narrow.dapui_layouts()
      H.eq(1, #l)
      H.eq("bottom", l[1].position)
    end)
    with_columns(200, function()
      local l = narrow.dapui_layouts()
      H.eq(2, #l)
      H.eq("left", l[1].position)
    end)
  end)

  it("a width change before open re-reads the layouts", function()
    require("lazy").load({ plugins = { "nvim-dap-ui" } })
    local dapui = require("dapui")
    with_columns(200, function()
      narrow.follow_dapui()
      dapui.setup({ layouts = narrow.dapui_layouts() })
    end)
    -- applied state is wide; now narrow
    with_columns(93, function()
      local seen
      local cfg = require("dapui.config")
      dapui.open({})
      seen = #cfg.layouts
      pcall(dapui.close, {})
      H.eq(1, seen, "dapui still had the wide layouts")
    end)
  end)
end)

-- The file tree took 40 of the 93 columns, stayed open after a file was picked, and spent its first row on the
-- full path of the project.
describe("file tree", function()
  local function project()
    local dir = vim.fs.normalize(vim.uv.fs_realpath(H.tmpdir())) .. "/myproject"
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "alpha" }, dir .. "/alpha.txt")
    vim.cmd.cd(vim.fn.fnameescape(dir))
    return dir
  end

  local function tree_win()
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "neo-tree" then
        return w
      end
    end
  end

  local function open_tree(dir)
    vim.cmd("silent! only | enew!")
    require("lazy").load({ plugins = { "neo-tree.nvim" } })
    require("neo-tree.command").execute({ action = "focus", dir = dir })
    local win = H.wait_for(tree_win, 8000, "tree window")
    H.wait_for(function()
      local l = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      return table.concat(l, "\n"):find("alpha.txt", 1, true)
    end, 8000, "tree drawn")
    return win
  end

  local function close_tree()
    require("neo-tree.command").execute({ action = "close" })
  end

  local function open_alpha(win)
    vim.api.nvim_set_current_win(win)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for i, l in ipairs(lines) do
      if l:find("alpha.txt", 1, true) then
        vim.api.nvim_win_set_cursor(win, { i, 0 })
      end
    end
    H.feed("<cr>")
    H.wait_for(function()
      return vim.api.nvim_buf_get_name(0):match("alpha%.txt$")
    end, 5000, "the file opened")
  end

  it("is narrower in a narrow editor: a quarter or so, between 24 and 40 columns", function()
    with_columns(93, function()
      H.eq(26, narrow.tree_width())
    end)
    with_columns(60, function()
      H.eq(24, narrow.tree_width())
    end)
    with_columns(200, function()
      H.eq(40, narrow.tree_width())
    end)
    with_columns(93, function()
      local win = open_tree(project())
      H.eq(26, vim.api.nvim_win_get_width(win))
      close_tree()
    end)
  end)

  it("closes after a file is picked at 93 columns, stays open in a wide editor", function()
    with_columns(93, function()
      local win = open_tree(project())
      open_alpha(win)
      H.wait_for(function()
        return tree_win() == nil
      end, 5000, "the tree closed")
    end)
    with_columns(200, function()
      local win = open_tree(project())
      open_alpha(win)
      vim.wait(300)
      H.ok(tree_win(), "the wide editor keeps the tree")
      close_tree()
    end)
  end)

  it("names the project folder on its first row, not the whole path", function()
    with_columns(93, function()
      local win = open_tree(project())
      local first = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1]
      H.has(first, "myproject")
      H.not_ok(first:find("/", 1, true), "a path on the first row: " .. first)
      close_tree()
    end)
  end)
end)
