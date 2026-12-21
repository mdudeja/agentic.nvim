--- A read-only markdown window for reports (`:AgenticStats`, `:AgenticSkills`).
---@class Agentic.ui.scratch
local M = {}

--- Opens `lines` in a new split at the bottom; `q` closes it.
---@param lines string[]
---@return integer buf
function M.open(lines)
  vim.cmd("botright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "markdown"
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, nowait = true, desc = "Close" })
  return buf
end

return M
