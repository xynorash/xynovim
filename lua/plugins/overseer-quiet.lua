-- One popup per test run. overseer.nvim runs neotest through its strategy and its default components include
-- `on_complete_notify` ("neotest SUCCESS"), on top of the "tests: 1 passed" notice / results panel of
-- config/test_ui.lua (which also opens by itself on a failure). The neotest tasks drop the notification and
-- keep the rest (status, disposal); other overseer tasks keep theirs.
--
-- And what overseer writes to the file neotest reads must be what the job sent. Its `on_output_write_file`
-- puts a line break in front of every chunk (the branch for "continues the last line" tests `i == 0`, which no
-- Lua index is), so a line was cut wherever a read happened to end: a test result line or a panic message
-- split in two, a failure without output. Only the items inside one chunk are separate lines.
local function write_chunk(self, _, data)
  for i, chunk in ipairs(data) do
    if i > 1 then
      self.output_file:write("\n")
    end
    self.output_file:write(chunk)
  end
end

local function keep_chunked_lines()
  local ok, definition = pcall(require, "overseer.component.on_output_write_file")
  if not ok or definition._xyno_chunks then
    return
  end
  definition._xyno_chunks = true
  local constructor = definition.constructor
  definition.constructor = function(params)
    local component = constructor(params)
    -- binary: in text mode Windows turns the job's "\r\n" into "\r\r\n"
    component.on_init = function(self)
      vim.fn.mkdir(vim.fs.dirname(params.filename), "p")
      self.output_file = assert(io.open(params.filename, "wb"))
    end
    component.on_reset = function(self)
      self.output_file:close()
      self.output_file = assert(io.open(params.filename, "wb"))
    end
    component.on_output = write_chunk
    return component
  end
end

return {
  "stevearc/overseer.nvim",
  -- cargo tasks get the :RustContext features / target (config/overseer_context.lua)
  init = function()
    vim.api.nvim_create_autocmd("User", {
      pattern = "LazyLoad",
      callback = function(ev)
        if ev.data == "overseer.nvim" then
          vim.schedule(function()
            require("config.overseer_context").setup()
          end)
        end
      end,
    })
  end,
  opts = function(_, opts)
    opts.component_aliases = opts.component_aliases or {}
    opts.component_aliases.default_neotest = opts.component_aliases.default_neotest
      or {
        "on_exit_set_status",
        { "on_complete_dispose", require_view = { "SUCCESS", "FAILURE" } },
      }
    keep_chunked_lines()
  end,
}
