--- Listing sessions without the active agent connection:
---   * Gemini has no ACP `session/list`; its CLI lists (`--list-sessions`) and
---     deletes (`--delete-session <uuid>`) instead. Listing may make a small
---     model call (it summarises the previous session), so it only runs when
---     the user asks every agent.
---   * `probe` starts another agent briefly, lists its sessions and stops it.
---@class Agentic.acp.listing
local M = {}

local PROBE_TIMEOUT_MS = 20000

--- Seconds ago, from Gemini's relative times ("5 minutes ago", "just now").
---@param text string
---@return integer?
function M.ago_seconds(text)
  text = text:lower()
  if text:find("just now") then
    return 0
  end
  local n, unit = text:match("(%d+)%s+(%a+)")
  n = tonumber(n) or (text:match("^an?%s") and 1)
  unit = unit or text:match("^an?%s+(%a+)")
  if not n or not unit then
    return nil
  end
  local scale = {
    second = 1,
    minute = 60,
    hour = 3600,
    day = 86400,
    week = 604800,
    month = 2592000,
    year = 31536000,
  }
  return n * (scale[unit:gsub("s$", "")] or 0)
end

--- Parses `gemini --list-sessions` output:
--- `  N. <title> (<relative time>[, current]) [<uuid>]`.
---@param output string
---@return table[] sessions `{ sessionId, title, updatedAt (epoch) }`
function M.parse_gemini(output)
  local out = {}
  for line in output:gmatch("[^\n]+") do
    local title, when, id = line:match("^%s*%d+%.%s+(.-)%s+%(([^()]*)%)%s+%[([%w%-]+)%]%s*$")
    if id then
      local ago = M.ago_seconds((when:gsub(",%s*current", "")))
      out[#out + 1] = { sessionId = id, title = title, updatedAt = ago and (os.time() - ago) or nil }
    end
  end
  return out
end

---@param root string
---@param cb fun(sessions: table[]?, err: string?)
function M.gemini_list(root, cb)
  local ok, err = pcall(vim.system, { "gemini", "--list-sessions" }, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        return cb(nil, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or ("exit " .. res.code))
      end
      cb(M.parse_gemini(res.stdout or ""))
    end)
  end)
  if not ok then
    cb(nil, tostring(err))
  end
end

---@param root string
---@param id string
---@param cb fun(err: string?)
function M.gemini_delete(root, id, cb)
  local ok, err = pcall(vim.system, { "gemini", "--delete-session", id }, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      local stderr = vim.trim(res.stderr or "")
      -- It reports some failures on stderr with exit code 0.
      if
        res.code ~= 0
        or stderr:find("Invalid session")
        or stderr:find("Failed to delete")
        or stderr:find("Cannot delete")
      then
        return cb(stderr ~= "" and stderr or ("exit " .. res.code))
      end
      cb(nil)
    end)
  end)
  if not ok then
    cb(tostring(err))
  end
end

--- Starts `provider`'s agent, lists its sessions for `root`, and stops it.
---@param provider string
---@param root string
---@param cb fun(sessions: table[]?, err: string?)
function M.probe(provider, root, cb)
  root = vim.fs.normalize(root)
  if provider == "gemini" then
    return M.gemini_list(root, cb)
  end
  local agent = require("agentic.acp.agent")
  local cmd, env = agent.command(provider)
  if not cmd or vim.fn.executable(cmd[1]) ~= 1 then
    return cb(nil, "not installed")
  end

  require("agentic.secrets").resolve(env, function(resolved, secret_err)
    if secret_err then
      return cb(nil, secret_err)
    end
    local finished = false
    local conn, timer
    local function finish(sessions, err)
      if finished then
        return
      end
      finished = true
      if timer then
        timer:stop()
        timer:close()
      end
      if conn then
        conn:close()
      end
      cb(sessions, err)
    end

    conn = require("agentic.acp.jsonrpc").spawn({
      cmd = cmd,
      cwd = root,
      env = resolved,
      on_request = function(_, _, respond)
        respond(nil, { message = "listing sessions only" })
      end,
      on_notification = function() end,
      on_exit = function(code)
        finish(nil, "exited (code " .. tostring(code) .. ")")
      end,
    })
    if not conn then
      return cb(nil, "could not start")
    end
    timer = vim.uv.new_timer()
    if timer then
      timer:start(
        PROBE_TIMEOUT_MS,
        0,
        vim.schedule_wrap(function()
          finish(nil, "timed out")
        end)
      )
    end

    conn:request("initialize", {
      protocolVersion = 1,
      clientInfo = { name = "agentic.nvim", version = require("agentic.version").string },
      clientCapabilities = vim.empty_dict(),
    }, function(init, err)
      if err then
        return finish(nil, err.message)
      end
      local caps = type(init.agentCapabilities) == "table" and init.agentCapabilities or {}
      local list = vim.tbl_get(caps, "sessionCapabilities", "list")
      if list == nil or list == vim.NIL or list == false then
        return finish(nil, "can't list sessions")
      end
      local all = {}
      local function page(cursor)
        conn:request("session/list", { cwd = root, cursor = cursor }, function(res, list_err)
          if list_err then
            return finish(nil, list_err.message)
          end
          vim.list_extend(all, type(res.sessions) == "table" and res.sessions or {})
          local next_cursor = res.nextCursor ~= vim.NIL and res.nextCursor or nil
          if next_cursor and next_cursor ~= cursor then
            return page(next_cursor)
          end
          finish(all)
        end)
      end
      page(nil)
    end)
  end)
end

return M
