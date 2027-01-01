--- Turn checkpoints: the whole working tree is snapshotted into git before
--- each user turn (`agentic.acp.checkpoints`, `checkpoints` in the config).
--- Each turn's `## You` header then offers a rollback (`<CR>`), and a turn that
--- changed files ends with a "N files changed — <CR> to review" line (see
--- `agentic.ui.review`).
---
--- With git worktrees, every checkout is snapshotted, and each has its own
--- review line and is rolled back on its own.
---
--- Checkpoint paths are relative to their checkout's root in the results.
---@class Agentic.checkpoints
local M = {}

local api = require("agentic.rpc.api")
local util = require("agentic.util")

---@class Agentic.checkpoint
---@field sha string
---@field sessionId string?
---@field kind "turn"|"restore"
---@field prompt string
---@field createdAt string

---@class Agentic.checkpoint.change
---@field path string -- relative to the checkout's root
---@field status "added"|"modified"|"deleted"
---@field added integer
---@field removed integer
---@field binary boolean

--- A checkout with what a turn changed in it.
---@class Agentic.checkpoint.changed : Agentic.api.checkout
---@field sha string -- its checkpoint from before the turn
---@field files Agentic.checkpoint.change[]

---@param sha string
---@return string
function M.short(sha)
  return sha:sub(1, 8)
end

--- `3 files changed (+40/-12)`
---@param files Agentic.checkpoint.change[]
---@return string
function M.summary(files)
  local added, removed = 0, 0
  for _, f in ipairs(files) do
    added = added + f.added
    removed = removed + f.removed
  end
  return string.format("%d file%s changed (+%d/-%d)", #files, #files == 1 and "" or "s", added, removed)
end

--- ` in <name>` for a checkout other than the workspace's, else "".
---@param checkout Agentic.api.checkout
---@return string
function M.place(checkout)
  return checkout.current and "" or " in " .. checkout.name
end

--- Calls `cb` with the only checkout of the list, or the one the user picks.
---@generic T: Agentic.api.checkout
---@param checkouts T[] with `files` to show what changed in them
---@param prompt string
---@param cb fun(checkout: T)
function M.choose(checkouts, prompt, cb)
  if #checkouts <= 1 then
    if checkouts[1] then
      cb(checkouts[1])
    end
    return
  end
  util.select(checkouts, {
    prompt = prompt,
    format_item = function(c)
      local label = c.name .. (c.current and " (this workspace)" or "")
      return c.files and #c.files > 0 and label .. ": " .. M.summary(c.files) or label
    end,
  }, function(c)
    if c then
      cb(c)
    end
  end)
end

--- Reloads buffers whose files changed on disk (agents write files
--- themselves, and so does a rollback).
function M.reload()
  pcall(vim.cmd.checktime)
end

---@return integer?
local function transcript()
  local buf = util.getState().main_buffer
  return buf and vim.api.nvim_buf_is_valid(buf) and buf or nil
end

--- How a turn's checkpoint is titled: its prompt's first non-blank line, at
--- most `checkpoints.title_max` characters.
---@param text string
---@return string
local function title(text)
  for line in vim.gsplit(text or "", "\n", { plain = true }) do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed:sub(1, require("agentic.acp.checkpoints").options().title_max or 72)
    end
  end
  return ""
end

--- The session's checkpoints of one checkout, newest first. `cb(nil, nil, reason)` when
--- checkpoints are off or unavailable (or the request failed).
---@param limit integer?
---@param cb fun(checkpoints: Agentic.checkpoint[]?, root: string?, reason: string?)
---@param checkout string? its folder (default: the workspace's)
function M.list(limit, cb, checkout)
  api.list_checkpoints(util.getState().session_id, limit, function(result, err)
    if err or not result or not result.enabled then
      cb(nil, nil, err and err.message or (result and result.reason) or nil)
      return
    end
    cb(result.checkpoints or {}, result.root)
  end, checkout)
end

--- The newest checkpoint taken before a turn, for `:AgenticReview` without
--- an argument.
---@param cb fun(checkpoint: Agentic.checkpoint?)
function M.latest_turn(cb)
  M.list(20, function(list, _, reason)
    for _, c in ipairs(list or {}) do
      if c.kind == "turn" then
        cb(c)
        return
      end
    end
    if not list then
      util.notify(reason or "Checkpoints are unavailable", vim.log.levels.WARN)
    else
      util.notify("No checkpoints yet", vim.log.levels.WARN)
    end
    cb(nil)
  end)
end

--- The latest turn's checkpoint, and the checkouts that changed since. Without
--- one (or when checkpoints are off) `checkpoint` is nil.
---@param cb fun(checkpoint: Agentic.checkpoint?, changed: Agentic.checkpoint.changed[])
function M.latest_changes(cb)
  M.list(20, function(list)
    local turn = vim.iter(list or {}):find(function(c) ---@param c Agentic.checkpoint
      return c.kind == "turn"
    end)
    if not turn then
      return cb(nil, {})
    end
    api.turn_changes(turn.sha, function(result, err)
      if util.ok(result, err) and result then
        cb(turn, result.changed)
      end
    end)
  end)
end

--- The checkouts with what the latest turn changed in each, changed ones first.
---@param checkouts Agentic.api.checkout[]
---@param cb fun(checkouts: Agentic.api.checkout[])
function M.with_changes(checkouts, cb)
  M.latest_changes(function(_, changed)
    local known = {}
    for _, c in ipairs(changed) do
      known[c.root] = true
    end
    local rest = vim.tbl_filter(function(c)
      return not known[c.root]
    end, checkouts)
    cb(vim.list_extend(vim.list_extend({}, changed), rest))
  end)
end

--- Called when a turn's `client/ask` completes. Ties the turn's checkpoint
--- to its `## You` header (`prompt_row`) and, when files changed since,
--- appends a line that opens the review, for each checkout that changed.
---@param prompt_row integer? 0-based header row from `render.user_prompt`
---@param prompt string the prompt text sent
---@param done? fun() called once everything is in the transcript
function M.after_turn(prompt_row, prompt, done)
  done = done or function() end
  M.reload()
  M.list(5, function(list)
    if not list then
      return done()
    end
    -- Turns are sequential, so this turn's checkpoint is the newest one with
    -- its prompt (unless a queued prompt already started the next turn).
    local want, checkpoint = title(prompt), nil
    for _, c in ipairs(list) do
      if c.kind == "turn" then
        if c.prompt == want then
          checkpoint = c
          break
        end
        checkpoint = checkpoint or c
      end
    end
    if not checkpoint then
      return done()
    end

    local render = require("agentic.ui.render")
    local buf = transcript()
    local header = buf and prompt_row and vim.api.nvim_buf_get_lines(buf, prompt_row, prompt_row + 1, false)[1]
    if buf and prompt_row and header == "## You" then
      render.mark(buf, prompt_row, { checkpoint = checkpoint.sha })
      render.hint(buf, prompt_row, "  ↺ <CR> to roll back to before this turn")
    end

    api.turn_changes(checkpoint.sha, function(result, err)
      buf = transcript()
      if err or not result or not buf then
        return done()
      end
      for _, c in ipairs(result.changed) do ---@cast c Agentic.checkpoint.changed
        local row = render.notice(buf, M.summary(c.files) .. M.place(c) .. " — <CR> to review")
        render.mark(buf, row, { review = c.sha })
      end
      done()
    end)
  end)
end

--- Modified buffers whose files a rollback would overwrite.
---@param root string the checkout rolled back
---@return integer
local function unsaved(root)
  local n = 0
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_loaded(b)
      and vim.bo[b].modified
      and vim.bo[b].buftype == ""
      and vim.startswith(vim.api.nvim_buf_get_name(b), root .. "/")
    then
      n = n + 1
    end
  end
  return n
end

--- Restores the working tree checkpoint `sha` is of, after confirming. A
--- backup checkpoint is recorded first, so this can be undone.
---@param sha string
---@param on_done? fun(result: table)
function M.rollback(sha, on_done)
  api.checkpoint_checkout(sha, function(checkout, failed)
    if not util.ok(checkout, failed) or not checkout then
      return
    end
    local what = "the workspace"
    if not checkout.alone then
      what = ("%s (%s)"):format(checkout.name, vim.fn.fnamemodify(checkout.root, ":~"))
    end
    local prompt = ("Roll %s back to checkpoint %s?"):format(what, M.short(sha))
    local notes = {}
    if checkout.unlabelled and not checkout.alone then
      notes[#notes + 1] = "an old checkpoint, assumed to be of this checkout"
    end
    local modified = unsaved(checkout.root)
    if modified > 0 then
      notes[#notes + 1] = ("%d unsaved buffer%s"):format(modified, modified == 1 and "" or "s")
    end
    if #notes > 0 then
      prompt = ("%s (%s)"):format(prompt, table.concat(notes, "; "))
    end
    util.select({ "Roll back", "Cancel" }, { prompt = prompt }, function(choice)
      if choice ~= "Roll back" then
        return
      end
      api.restore_checkpoint(sha, nil, function(result, err)
        if not util.ok(result, err) or not result then
          return
        end
        M.reload()
        local message = string.format(
          "Rolled %sback to %s: %d restored, %d deleted (backup %s — :AgenticCheckpoints to undo)",
          checkout.alone and "" or checkout.name .. " ",
          M.short(sha),
          #(result.restored or {}),
          #(result.deleted or {}),
          M.short(result.backup or "")
        )
        util.notify(message)
        local buf = transcript()
        if buf then
          require("agentic.ui.render").notice(buf, message)
        end
        if on_done then
          on_done(result)
        end
      end)
    end)
  end)
end

--- Rolls back to before a turn, in the checkout that changed since; asks which
--- one when there are several.
---@param sha string the turn's checkpoint of the workspace
function M.rollback_turn(sha)
  api.turn_changes(sha, function(result, err)
    if not util.ok(result, err) or not result then
      return
    end
    if #result.changed == 0 then
      return util.notify("Nothing to roll back: no changes since that turn")
    end
    M.choose(result.changed, "Roll back which checkout?", function(c)
      M.rollback(c.sha)
    end)
  end)
end

return M
