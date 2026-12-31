--- Grows the composer with its text, up to `size.max_height`, and shrinks it
--- back. Only as a split above or below other windows: floats keep their size.
---@class Agentic.ui.fit
local M = {}

--- `base` is the height the composer had before it grew (nil while it isn't
--- grown), `override` edgy's per-window height then, if any, and `want` the
--- height last asked for.
---@type { win: integer?, base: integer?, override: integer?, want: integer? }
local st = {}

--- edgy's object for `win`, when edgy lays it out (and so sets its height).
---@param win integer
---@return table?
local function edgy_window(win)
  if not package.loaded["edgy"] then
    return nil
  end
  local ok, window = pcall(function()
    return require("edgy.window").cache[win]
  end)
  return ok and window or nil
end

---@param win integer
---@param height integer? nil: back to what it was
local function set_height(win, height)
  if edgy_window(win) then
    -- edgy's own per-window override; without it, edgy's configured size.
    vim.w[win].edgy_height = height or st.override
    -- It restores the cursor it last saw, but doesn't look in Insert mode.
    pcall(function()
      require("edgy.state").update({ win = win })
    end)
    pcall(require("edgy.layout").update)
  else
    require("agentic.compat").win_set_height(win, height or st.base)
  end
end

--- Screen lines taken by the text from line `from` on, and the lines under it
--- (chips).
---@param win integer
---@param from integer? 1-based; the first
---@return integer
local function content_height(win, from)
  local info = vim.fn.getwininfo(win)[1]
  return vim.api.nvim_win_text_height(win, { start_row = (from or 1) - 1 }).all + (info and info.winbar or 0)
end

--- Scrolls back to fill the window when there is room left under the text:
--- typing scrolls it before it has grown.
---@param win integer
function M.fill(win)
  local first = vim.fn.line("w0", win)
  local height = vim.api.nvim_win_get_height(win)
  local top = first
  while top > 1 and content_height(win, top - 1) <= height do
    top = top - 1
  end
  if top < first then
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ topline = top, topfill = 0, skipcol = 0 })
    end)
  end
end

--- Fits `win` to its text. Does nothing while the height the text needs stays
--- the same, so a height the user set by hand is kept until it changes.
---@param win integer?
---@param opts Agentic.config.win
function M.update(win, opts)
  local max = opts.size and opts.size.max_height
  if not win or not vim.api.nvim_win_is_valid(win) or not max then
    return
  end
  if opts.split == "left" or opts.split == "right" or vim.api.nvim_win_get_config(win).relative ~= "" then
    return
  end
  if st.win ~= win then
    st = { win = win }
  end

  local buf = vim.api.nvim_win_get_buf(win)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
  local empty = #lines < 2 and (lines[1] or "") == ""
  -- An empty composer (just the hint) goes back to its normal height.
  local want = empty and 0 or math.min(content_height(win), math.floor(vim.o.lines * max))
  if want ~= st.want then
    st.want = want
    if not st.base then
      local edgy = edgy_window(win)
      -- edgy animates: its target, not the height on the way there.
      local height = edgy and tonumber(edgy.height) or vim.api.nvim_win_get_height(win)
      if want > height then
        st.base, st.override = height, vim.w[win].edgy_height
        set_height(win, want)
      end
    elseif want > st.base then
      set_height(win, want)
    else
      set_height(win, nil)
      st.base, st.override = nil, nil
    end
  end
  M.fill(win)
end

--- Fits `win` again after the editor was resized, when it was just given its
--- configured height.
---@param win integer
---@param opts Agentic.config.win
function M.refit(win, opts)
  st.want = nil
  -- Under edgy it is still grown: edgy keeps the override.
  if not edgy_window(win) then
    st.base = nil
  end
  M.update(win, opts)
end

return M
