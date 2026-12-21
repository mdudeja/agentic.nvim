--- Markdown in the transcript. The buffer keeps the `agentic` filetype (so
--- keymaps, lualine and edgy still match it) but is parsed as markdown: the
--- built-in tree-sitter highlighting covers headings, emphasis, code spans,
--- links, lists, tables and fenced code (in any language with a parser).
---
--- With render-markdown.nvim set up for the `agentic` filetype (the optional
--- spec in `agentic.deps` does that), it also renders the transcript. It only
--- re-renders on editor events, so text streamed in by the agent asks it to,
--- debounced.
---@class Agentic.ui.markdown
local M = {}

local DEBOUNCE_MS = 80

local registered = false

---@return boolean
local function enabled()
  return require("agentic.config").options.markdown ~= false
end

--- Whether render-markdown.nvim is loaded and attached to `buf`.
---@param buf integer
---@return boolean
local function rendered(buf)
  if not package.loaded["render-markdown"] then
    return false
  end
  local ok, manager = pcall(require, "render-markdown.core.manager")
  return ok and type(manager.attached) == "function" and manager.attached(buf) == true
end

---@type table<integer, uv.uv_timer_t>
local timers = {}

--- Asks render-markdown to re-render `buf` soon (debounced).
---@param buf integer
function M.refresh(buf)
  if not rendered(buf) then
    return
  end
  local timer = timers[buf]
  if not timer then
    timer = assert(vim.uv.new_timer())
    timers[buf] = timer
  end
  timer:stop()
  timer:start(
    DEBOUNCE_MS,
    0,
    vim.schedule_wrap(function()
      if vim.api.nvim_buf_is_valid(buf) and rendered(buf) then
        pcall(function()
          require("render-markdown.api").render({ buf = buf })
        end)
      end
    end)
  )
end

--- Parses `buf` as markdown and keeps render-markdown (if any) up to date.
---@param buf integer
function M.attach(buf)
  if not enabled() or vim.b[buf].agentic_markdown then
    return
  end
  vim.b[buf].agentic_markdown = true

  if not registered then
    registered = true
    -- Lets other tools (render-markdown, :InspectTree) find the parser too.
    pcall(vim.treesitter.language.register, "markdown", "agentic")
  end
  pcall(vim.treesitter.start, buf, "markdown")

  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function()
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(buf) then
          M.refresh(buf)
        end
      end)
    end,
    on_detach = function()
      local timer = timers[buf]
      timers[buf] = nil
      if timer and not timer:is_closing() then
        timer:close()
      end
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(buf) then
          vim.b[buf].agentic_markdown = nil
        end
      end)
    end,
  })
end

return M
