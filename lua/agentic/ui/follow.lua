--- Whether the transcript follows new output. It does until the user scrolls
--- up (or, in the transcript, moves the cursor off the last line), and again
--- once they are back at the end.
---@class Agentic.ui.follow
local M = {}

local util = require("agentic.util")

local following = true
--- Where the view was when last looked at, to tell what an event changed.
---@type integer?, integer?
local topline, cursor

---@return integer? win the transcript's window, when it is open
local function window()
  local state = util.getState()
  local win, buf = state.main_window, state.main_buffer
  if win and buf and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
    return win
  end
end

---@param win integer
---@return integer
local function last_line(win)
  return vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
end

---@param win integer
local function remember(win)
  topline = vim.fn.line("w0", win)
  cursor = vim.api.nvim_win_get_cursor(win)[1]
end

--- Whether the last line is on screen. One taller than the window never fits,
--- so having it at the top counts.
---@param win integer
---@return boolean
local function at_end(win)
  local last = last_line(win)
  return vim.fn.line("w$", win) >= last or vim.fn.line("w0", win) >= last
end

---@return boolean
function M.is_following()
  return following
end

--- Scrolls to the end and follows from there.
function M.start()
  following = true
  local win = window()
  if win then
    pcall(vim.api.nvim_win_set_cursor, win, { last_line(win), 0 })
    remember(win)
  end
end

--- Call after writing to the transcript: scrolls to the end, unless the user
--- is reading further up.
function M.update()
  if following then
    M.start()
  end
end

---@param group integer
function M.setup(group)
  -- Fires for scrolling by any means, also with the mouse from another window.
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      local win = window()
      local change = win and vim.v.event[tostring(win)]
      if not win or not change then
        return
      end
      if change.width ~= 0 or change.height ~= 0 then
        -- Resized (e.g. the composer opened below it), not scrolled by the user.
        M.update()
      else
        following = at_end(win)
      end
      remember(win)
    end,
  })

  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      local win = window()
      if not win or vim.api.nvim_get_current_win() ~= win then
        return
      end
      local line = vim.api.nvim_win_get_cursor(win)[1]
      -- When the view moved too, WinScrolled decides.
      if line ~= cursor and vim.fn.line("w0", win) == topline then
        following = line >= last_line(win)
      end
      cursor = line
    end,
  })

  -- Leaving with the end in view (e.g. back to the composer) follows again.
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      local win = window()
      if win and vim.api.nvim_get_current_win() == win then
        following = at_end(win)
      end
    end,
  })
end

return M
