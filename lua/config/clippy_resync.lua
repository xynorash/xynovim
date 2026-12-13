-- bacon-ls writes unsaved text into its shadow only on didChange; didOpen is not enough. A client that is
-- (re)started while a buffer has unsaved changes (:RustRestart, a crash restart, a :RustContext change) was
-- therefore linting the file on disk until the next keystroke: the warnings of the unsaved code vanished.
-- When such a client attaches to a modified buffer, its text is sent once more as a change.
local M = {}

function M.resync(client, buf)
  if not (vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified) then
    return false
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, true)
  local eol = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local text = table.concat(lines, eol) .. ((vim.bo[buf].eol or vim.bo[buf].fixeol) and eol or "")
  return client:notify("textDocument/didChange", {
    textDocument = {
      uri = (vim.uri and vim.uri.from_buf or vim.uri_from_bufnr)(buf),
      version = vim.lsp.util.buf_versions[buf] or 0,
    },
    contentChanges = { { text = text } },
  })
end

function M.setup()
  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("xynovim_clippy_resync", { clear = true }),
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      if client and client.name == "bacon_ls" then
        vim.schedule(function()
          if not client:is_stopped() then
            M.resync(client, ev.buf)
          end
        end)
      end
    end,
  })
end

return M
