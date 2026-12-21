--- Neovim API differences across the supported versions (0.11+). Uses the
--- current API where it exists and falls back to the one it replaced.
---@class Agentic.compat
local M = {}

local uri = type(vim.uri) == "table" and vim.uri or nil

--- `vim.uri.to_fname` (0.13), formerly `vim.uri_to_fname`.
---@param u string
---@return string
function M.uri_to_fname(u)
  if uri and uri.to_fname then
    return uri.to_fname(u)
  end
  ---@diagnostic disable-next-line: deprecated
  return vim.uri_to_fname(u)
end

--- `vim.uri.from_fname` (0.13), formerly `vim.uri_from_fname`.
---@param path string
---@return string
function M.uri_from_fname(path)
  if uri and uri.from_fname then
    return uri.from_fname(path)
  end
  ---@diagnostic disable-next-line: deprecated
  return vim.uri_from_fname(path)
end

--- Resizes a window: `nvim_win_resize` (0.13), formerly
--- `nvim_win_set_width`/`nvim_win_set_height`. -1 leaves that axis alone.
---@param win integer
---@param width integer
---@param height integer
local function resize(win, width, height)
  if vim.api.nvim_win_resize then
    vim.api.nvim_win_resize(win, width, height, {})
    return
  end
  if width >= 0 then
    ---@diagnostic disable-next-line: deprecated
    vim.api.nvim_win_set_width(win, width)
  end
  if height >= 0 then
    ---@diagnostic disable-next-line: deprecated
    vim.api.nvim_win_set_height(win, height)
  end
end

---@param win integer
---@param width integer
function M.win_set_width(win, width)
  resize(win, width, -1)
end

---@param win integer
---@param height integer
function M.win_set_height(win, height)
  resize(win, -1, height)
end

return M
