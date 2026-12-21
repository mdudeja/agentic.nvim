--- `:AgenticHandoff [provider]`: continue the current session's task on
--- another agent (or in a fresh session of the same one), ported from
--- agenticv2.
---
--- The notes are built from the transcript, so they work when the agent
--- stopped or ran out of quota, plus the files changed and the diff since the
--- session's first checkpoint. They're saved in the workspace's
--- `.agentic/handoffs/`, then a new session on the target agent opens with
--- the notes attached and the prompt filled in, ready to send.
---@class Agentic.handoff
local M = {}

local util = require("agentic.util")

---@class Agentic.config.handoff
---@field max_transcript_chars integer?
---@field max_diff_bytes integer?

---@return Agentic.config.handoff
local function options()
  local opts = (require("agentic.config").options or {}).handoff or {}
  return vim.tbl_extend("keep", opts, { max_transcript_chars = 60000, max_diff_bytes = 60000 })
end

--- Keeps the head and tail of `text` when it's longer than `max` characters.
---@param text string
---@param max integer
---@return string
function M.truncate(text, max)
  if #text <= max then
    return text
  end
  local head = math.floor(max * 0.3)
  local tail = max - head
  return text:sub(1, head)
    .. ("\n\n[… %d characters omitted …]\n\n"):format(#text - max)
    .. text:sub(#text - tail + 1)
end

--- The conversation in the transcript buffer: everything from the first
--- `## You` (the help above it is left out).
---@param buf integer?
---@return string
function M.transcript(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return ""
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local first
  for i, line in ipairs(lines) do
    if line == "## You" then
      first = i
      break
    end
  end
  if not first then
    return ""
  end
  local text = vim.trim(table.concat(vim.list_slice(lines, first), "\n"))
  return M.truncate(text, options().max_transcript_chars)
end

---@class Agentic.handoff.doc
---@field from string
---@field to string
---@field transcript string
---@field base string? -- the session's first checkpoint
---@field changes Agentic.acp.Change[]
---@field diff string

---@param doc Agentic.handoff.doc
---@return string
function M.render(doc)
  local lines = {
    ("# Handoff from %s to %s"):format(doc.from, doc.to),
    "",
    ("_Written %s. The previous agent may have stopped mid-task._"):format(os.date("%Y-%m-%d %H:%M")),
    "",
    "## Conversation so far",
    "",
    doc.transcript ~= "" and doc.transcript or "(empty)",
    "",
  }
  if #doc.changes > 0 then
    vim.list_extend(lines, {
      ("## Files changed since the session started (checkpoint %s)"):format(doc.base:sub(1, 8)),
      "",
    })
    for _, c in ipairs(doc.changes) do
      lines[#lines + 1] = ("- %s `%s` (+%d/-%d)"):format(c.status, c.path, c.added, c.removed)
    end
    vim.list_extend(lines, { "", "## Diff", "", "```diff", M.truncate(doc.diff, options().max_diff_bytes), "```", "" })
  end
  vim.list_extend(lines, {
    "## Instructions",
    "",
    "Continue the task above. The files on disk are the source of truth: check their current state before editing.",
  })
  return table.concat(lines, "\n")
end

--- Providers a handoff can go to.
---@return string[]
function M.targets()
  return vim.fn.sort(require("agentic.config").provider_names())
end

--- Opens a fresh session on `to` (switching agents when needed), then calls
--- `on_ready(ok)`.
---@param to string
---@param name string
---@param on_ready fun(ok: boolean)
local function open_target(to, name, on_ready)
  local state = util.getState()
  if to ~= state.provider then
    return require("agentic.ui.providers").switch(to, { fresh = name, on_ready = on_ready })
  end
  require("agentic.rpc.api").new_session(name, function(result, err)
    if not util.ok(result, err) then
      return on_ready(false)
    end
    local main = require("agentic.ui.main").get()
    main:reset_transcript(name)
    main:_sync_config_options()
    on_ready(true)
  end)
end

--- The session's earliest turn checkpoint, its changes and diff since.
---@param session_id string
---@param cb fun(base: string?, changes: Agentic.acp.Change[], diff: string)
local function since_start(session_id, cb)
  local checkpoints = require("agentic.acp.checkpoints")
  local root = require("agentic.config").root()
  if not checkpoints.options().enabled then
    return cb(nil, {}, "")
  end
  require("agentic.acp.async").run(function()
    local ok, base, changes, diff = pcall(function()
      if not checkpoints.toplevel(root) then
        return nil, {}, ""
      end
      local turns = vim.tbl_filter(function(c)
        return c.kind == "turn"
      end, checkpoints.list(root, { session_id = session_id }))
      local first = turns[#turns]
      if not first then
        return nil, {}, ""
      end
      return first.sha, checkpoints.changes(root, first.sha), checkpoints.diff(root, first.sha)
    end)
    if not ok then
      require("agentic.ui.log").warn("Handoff: no diff: " .. checkpoints.message(base))
      return cb(nil, {}, "")
    end
    cb(base, changes, diff)
  end)
end

--- Hands the current session off to provider `to`.
---@param to string
function M.run(to)
  local config = require("agentic.config")
  local state = util.getState()
  if not config.options.providers[to] then
    return util.notify("Unknown provider: " .. tostring(to), vim.log.levels.ERROR)
  end
  if not state.session_id then
    return util.notify("No session to hand off", vim.log.levels.WARN)
  end
  if state.streaming then
    return util.notify("Wait for the turn to finish (or cancel it) before handing off", vim.log.levels.WARN)
  end
  local transcript = M.transcript(state.main_buffer)
  if transcript == "" then
    return util.notify("Nothing to hand off yet", vim.log.levels.WARN)
  end
  local from_id = state.provider or config.options.provider
  local from, target = config.provider_info(from_id).name, config.provider_info(to).name
  util.notify(("Preparing the handoff to %s…"):format(target))

  since_start(state.session_id, function(base, changes, diff)
    local text = M.render({ from = from, to = target, transcript = transcript, base = base, changes = changes, diff = diff })
    local root = config.root()
    local name = ("%s-%s-to-%s.md"):format(os.date("%Y%m%d-%H%M%S"), from_id, to)
    local dir = vim.fs.joinpath(require("agentic.acp.records").dir(root), "handoffs")
    local path = vim.fs.joinpath(dir, name)
    require("agentic.acp.records").ensure_dir(root, function()
      require("agentic.acp.fs").write_file(path, text, function(err)
        if err then
          return util.notify("Could not write the handoff: " .. tostring(err), vim.log.levels.ERROR)
        end
        local shown = vim.fn.fnamemodify(path, ":~:.")
        open_target(to, "Handoff from " .. from, function(ok)
          if not ok then
            return util.notify("Handoff notes saved to " .. shown .. ", but no session opened", vim.log.levels.WARN)
          end
          require("agentic.context").add_file(path)
          local composer = util.getState().chat_buffer
          if composer and vim.api.nvim_buf_is_valid(composer) then
            vim.api.nvim_buf_set_lines(composer, 0, -1, false, {
              "Continue the task from the attached handoff notes (" .. shown .. ").",
            })
          end
          local review = base and (" · :AgenticReview " .. base:sub(1, 8) .. " shows the whole task") or ""
          util.notify(("Handed off %s → %s (%s)%s"):format(from, target, shown, review))
        end)
      end)
    end)
  end)
end

--- `:AgenticHandoff` without an argument: pick the target.
function M.pick()
  local config = require("agentic.config")
  util.select(M.targets(), {
    prompt = "Hand off to",
    format_item = function(id)
      return config.provider_info(id).name
    end,
  }, function(choice)
    if choice then
      M.run(choice)
    end
  end)
end

return M
