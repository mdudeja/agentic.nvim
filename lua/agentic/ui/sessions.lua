--- Sessions view: the agent's sessions for the workspace, with the operations
--- the connected agent supports.
---
--- Rendered as a snacks picker (fuzzy list + details preview) when available,
--- else `vim.ui.select` for the session followed by one for the action.
--- Which actions are offered comes from the agent's ACP capabilities (from
--- `initialize`); when they're unknown, every action is offered and the
--- agent's error explains any refusal.
---@class Agentic.ui.sessions
local M = {}

local util = require("agentic.util")
local api = require("agentic.rpc.api")

--- Whether the agent advertises a capability (dotted path, e.g.
--- `"sessionCapabilities.delete"`). Unknown capabilities (no agent yet)
--- count as allowed.
---@param path string
---@return boolean
function M.can(path)
  local caps = util.getState().agent_capabilities
  if type(caps) ~= "table" then
    return true
  end
  local value = vim.tbl_get(caps, unpack(vim.split(path, ".", { plain = true })))
  return value ~= nil and value ~= false and value ~= vim.NIL
end

---@class Agentic.session
---@field id string
---@field name string
---@field provider string -- the agent it belongs to
---@field status string?
---@field mode string?
---@field archived boolean
---@field updated integer? -- epoch seconds
---@field current boolean
---@field prompted boolean -- false when agentic knows it never had a turn
---@field recorded boolean -- agentic started or opened it (else only the agent knows it)
---@field used integer? -- epoch seconds agentic last opened or prompted it

--- The active provider.
---@return string
local function active()
  local state = util.getState()
  return state.provider or require("agentic.config").options.provider
end

--- Epoch seconds from an ISO 8601 UTC time (`2026-12-21T09:15:00Z`).
---@param iso string
---@return integer?
function M.parse_utc(iso)
  local y, mo, d, h, mi, sec = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then
    return nil
  end
  local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = sec, isdst = false })
  -- `os.time` read those fields as local time; shift by the UTC offset.
  local now = os.time()
  local offset = os.difftime(now, os.time(os.date("!*t", now) --[[@as osdateparam]]))
  return math.floor(t + offset)
end

--- Normalises a listed session (`sessionId/title/updatedAt` from the agent or
--- agentic's record; `id/name` also accepted).
---@param raw table
---@return Agentic.session?
function M.normalize(raw)
  local id = raw.id or raw.sessionId
  if type(id) ~= "string" then
    return nil
  end
  local updated = raw.updatedAt or raw.updated_at
  if type(updated) == "number" then
    updated = updated > 1e11 and math.floor(updated / 1000) or updated
  elseif type(updated) == "string" then
    updated = M.parse_utc(updated)
  else
    updated = nil
  end
  local name = raw.name or raw.title or raw.sessionName
  local provider = (type(raw.provider) == "string" and raw.provider) or active()
  local state = util.getState()
  return {
    id = id,
    provider = provider,
    name = (name and name ~= vim.NIL and name ~= "") and name or ("session " .. id:sub(1, 8)),
    status = raw.status ~= vim.NIL and raw.status or nil,
    mode = raw.mode ~= vim.NIL and raw.mode or nil,
    archived = raw.archived == true,
    updated = updated,
    current = id == state.session_id and provider == active(),
    prompted = raw.prompted ~= false and raw.lastPromptAt ~= vim.NIL,
    recorded = type(raw.sources) == "table" and vim.tbl_contains(raw.sources, "record") or false,
    used = type(raw.usedAt) == "number" and raw.usedAt or nil,
  }
end

--- Current session first, then most recently updated; archived ones last.
---@param list Agentic.session[]
function M.sort(list)
  table.sort(list, function(a, b)
    if a.current ~= b.current then
      return a.current
    end
    if a.archived ~= b.archived then
      return not a.archived
    end
    return (a.updated or 0) > (b.updated or 0)
  end)
end

---@param ts integer?
---@return string
local function ago(ts)
  if not ts then
    return ""
  end
  local d = os.time() - ts
  if d < 60 then
    return "just now"
  elseif d < 3600 then
    return string.format("%dm ago", math.floor(d / 60))
  elseif d < 86400 then
    return string.format("%dh ago", math.floor(d / 3600))
  elseif d < 86400 * 30 then
    return string.format("%dd ago", math.floor(d / 86400))
  end
  return os.date("%Y-%m-%d", ts) --[[@as string]]
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

---@class Agentic.session.action
---@field id string
---@field key string -- picker key
---@field desc string
---@field allowed fun(s: Agentic.session): (boolean, string?) -- ok, reason when not
---@field run fun(s: Agentic.session, done: fun(close: boolean?))

--- How switching to `s` would happen: `load` replays its history, `resume`
--- only reattaches. Nil (plus a reason) when neither is possible.
---@param s Agentic.session
---@return "load"|"resume"|nil
---@return string? reason
function M.switch_method(s)
  if s.current then
    return nil, "already the current session"
  end
  if s.provider ~= active() then
    -- Decided once that agent is running.
    return "load"
  end
  if M.can("loadSession") then
    return "load"
  end
  if M.can("sessionCapabilities.resume") then
    if s.status == "completed" then
      return nil, "completed sessions can't be resumed, and the agent can't load sessions"
    end
    return "resume"
  end
  return nil, "the agent supports neither loading nor resuming sessions"
end

--- Opens one of the active agent's sessions: resets the transcript, then
--- loads it (history replayed) or resumes it.
---@param s Agentic.session
---@param cb fun(ok: boolean)?
function M.open_session(s, cb)
  local method, reason = M.switch_method(s)
  if not method then
    util.notify(string.format("Can't open %s: %s", s.name, reason or "?"), vim.log.levels.WARN)
    return cb and cb(false)
  end
  require("agentic.ui.main").get():reset_transcript(s.name)
  local fn = method == "load" and api.load_session or api.resume_session
  fn(s.id, function(result, err)
    local ok = util.ok(result, err)
    if ok then
      util.getState().update("session_name", s.name)
      require("agentic.ui.main").get():_sync_config_options()
      util.notify("Switched to " .. s.name)
    end
    if cb then
      cb(ok)
    end
  end)
end

---@type Agentic.session.action[]
M.actions = {
  {
    id = "switch",
    key = "<CR>",
    desc = "switch to session",
    allowed = function(s)
      local method, reason = M.switch_method(s)
      return method ~= nil, reason
    end,
    run = function(s, done)
      if s.provider ~= active() then
        done(true)
        require("agentic.ui.providers").switch(s.provider, { session = s })
        return
      end
      M.open_session(s, function()
        done(true)
      end)
    end,
  },
  {
    id = "new",
    key = "<a-n>",
    desc = "new session",
    allowed = function()
      return true
    end,
    run = function(_, done)
      util.input({ prompt = "New session name (optional): " }, function(name)
        if name == nil then
          return done()
        end
        api.new_session(name ~= "" and name or nil, function(result, err)
          if util.ok(result, err) then
            require("agentic.ui.main").get():reset_transcript(name ~= "" and name or "New session")
            require("agentic.ui.main").get():_sync_config_options()
          end
          done(true)
        end)
      end)
    end,
  },
  {
    id = "rename",
    key = "<a-r>",
    desc = "rename",
    allowed = function()
      return true
    end,
    run = function(s, done)
      util.input({ prompt = "Rename session: ", default = s.name }, function(name)
        if not name or name == "" or name == s.name then
          return done()
        end
        api.rename_session(s.id, name, function(result, err)
          util.ok(result, err)
          done()
        end, s.provider)
      end)
    end,
  },
  {
    id = "delete",
    key = "<a-d>",
    desc = "delete",
    allowed = function(s)
      local ops = api.session_ops(s.provider)
      return ops.delete ~= nil, ops.delete_reason
    end,
    run = function(s, done)
      if vim.fn.confirm(string.format("Delete session %q?", s.name), "&Delete\n&Cancel", 2) ~= 1 then
        return done()
      end
      api.delete_session(s.id, function(result, err)
        if util.ok(result, err) then
          util.notify("Deleted " .. s.name)
          if s.current then
            util.getState().update("session_name", nil)
            require("agentic.ui.main").get():reset_transcript("No session (sending a prompt starts one)")
          end
        end
        done()
      end, s.provider)
    end,
  },
}

---@param id string
---@return Agentic.session.action?
local function action(id)
  for _, a in ipairs(M.actions) do
    if a.id == id then
      return a
    end
  end
end

--- Runs an action if it is allowed for `s`, else explains why not.
---@param a Agentic.session.action
---@param s Agentic.session?
---@param done fun(close: boolean?)
local function run(a, s, done)
  if not s and a.id ~= "new" then
    return
  end
  local allowed, reason = a.allowed(s --[[@as Agentic.session]])
  if not allowed then
    util.notify(string.format("Can't %s: %s", a.desc, reason or "not supported"), vim.log.levels.WARN)
    return
  end
  a.run(s --[[@as Agentic.session]], done)
end

-- ---------------------------------------------------------------------------
-- View
-- ---------------------------------------------------------------------------

--- Markdown details + available actions for the preview pane.
---@param s Agentic.session
---@return string
function M.details(s)
  local info = require("agentic.config").provider_info(s.provider)
  local lines = {
    "# " .. s.name,
    "",
    "- **agent:** " .. info.name,
    "- **id:** `" .. s.id .. "`",
  }
  if s.current then
    lines[#lines + 1] = "- **current session**"
  end
  if s.mode then
    lines[#lines + 1] = "- **mode:** " .. s.mode
  end
  if s.updated then
    lines[#lines + 1] = string.format("- **updated:** %s (%s)", os.date("%Y-%m-%d %H:%M", s.updated), ago(s.updated))
  end

  local available, unavailable = {}, {}
  for _, a in ipairs(M.actions) do
    local ok, reason = a.allowed(s)
    local desc = a.desc
    if a.id == "switch" and ok then
      if s.provider ~= active() then
        desc = desc .. " (switches to " .. info.name .. ")"
      else
        desc = desc .. (M.switch_method(s) == "load" and " (loads its history)" or " (resume)")
      end
    elseif a.id == "rename" and api.session_ops(s.provider).rename == "local" then
      desc = desc .. " (in agentic only: the agent can't rename sessions)"
    end
    if ok then
      available[#available + 1] = string.format("- `%s` %s", a.key, desc)
    else
      unavailable[#unavailable + 1] = string.format("- ~~%s~~: %s", desc, reason or "not supported")
    end
  end
  vim.list_extend(lines, { "", "## Actions", "" })
  vim.list_extend(lines, available)
  if #unavailable > 0 then
    vim.list_extend(lines, { "", "## Not available", "" })
    vim.list_extend(lines, unavailable)
  end
  return table.concat(lines, "\n")
end

---@class Agentic.sessions.opts
---@field all boolean? -- every agent's sessions (else the active agent's)
---@field ask_agents boolean? -- also ask each installed agent (slower; implies `all`)

--- Lists sessions, normalised and sorted (see `M.sort`).
---@param opts_or_cb Agentic.sessions.opts|fun(list: Agentic.session[]?)
---@param cb? fun(list: Agentic.session[]?) nil when the request failed
function M.fetch(opts_or_cb, cb)
  local opts = opts_or_cb
  if type(opts_or_cb) == "function" then
    opts, cb = {}, opts_or_cb
  end
  ---@cast opts Agentic.sessions.opts
  ---@cast cb fun(list: Agentic.session[]?)
  api.list_sessions({ all = opts.all, ask_agents = opts.ask_agents }, function(result, err)
    if not util.ok(result, err) then
      return cb(nil)
    end
    if result and result.error then
      util.notify("Some agents couldn't list their sessions: " .. result.error, vim.log.levels.WARN)
    end
    local list = {}
    for _, raw in ipairs(result and result.sessions or {}) do
      local s = type(raw) == "table" and M.normalize(raw)
      if s then
        list[#list + 1] = s
      end
    end
    M.sort(list)
    cb(list)
  end)
end

---@param opts Agentic.sessions.opts
---@return string
local function title(opts)
  if opts.all or opts.ask_agents then
    return "Agentic sessions · all agents"
  end
  return "Agentic sessions · " .. require("agentic.config").provider_info(active()).name
end

---@param s Agentic.session
---@param all boolean
---@return string
local function label(s, all)
  local icon = all and (require("agentic.config").provider_info(s.provider).icon .. " ") or ""
  return (s.current and "● " or "  ") .. icon .. s.name
end

---@param list Agentic.session[]
---@param opts Agentic.sessions.opts
local function open_snacks(Snacks, list, opts)
  local all = opts.all or opts.ask_agents or false
  local function items()
    local out = {}
    for _, s in ipairs(list) do
      out[#out + 1] = {
        text = table.concat({ s.name, s.id, s.provider, s.mode or "" }, " "),
        session = s,
        preview = { text = M.details(s), ft = "markdown", loc = false },
      }
    end
    return out
  end

  local actions, keys = {}, {}
  for _, a in ipairs(M.actions) do
    if a.id ~= "switch" then
      local name = "agentic_" .. a.id
      actions[name] = function(picker, item)
        run(a, item and item.session, function(close)
          if close then
            picker:close()
            return
          end
          M.fetch(opts, function(fresh)
            if fresh and not picker.closed then
              list = fresh
              picker:refresh()
            end
          end)
        end)
      end
      keys[a.key] = { name, mode = { "n", "i" }, desc = a.desc }
    end
  end
  actions.agentic_toggle_all = function(picker)
    picker:close()
    M.open({ all = not all })
  end
  keys["<C-a>"] = { "agentic_toggle_all", mode = { "n", "i" }, desc = all and "only this agent" or "all agents" }

  Snacks.picker({
    title = title(opts),
    finder = items,
    format = function(item)
      local s = item.session
      local info = require("agentic.config").provider_info(s.provider)
      local parts = { { s.current and "● " or "  ", s.current and "Special" or "Comment" } }
      if all then
        parts[#parts + 1] = { info.icon .. " ", "Comment" }
      end
      parts[#parts + 1] = { s.name, s.current and "Special" or "Normal" }
      parts[#parts + 1] = { "  " .. ago(s.updated), "Comment" }
      return parts
    end,
    preview = "preview",
    confirm = function(picker, item)
      if not item then
        return
      end
      run(action("switch") --[[@as Agentic.session.action]], item.session, function()
        picker:close()
      end)
    end,
    actions = actions,
    win = { input = { keys = keys }, list = { keys = keys } },
  })
end

---@param list Agentic.session[]
---@param opts Agentic.sessions.opts
local function open_select(list, opts)
  local all = opts.all or opts.ask_agents or false
  local toggle = all and "» Only this agent" or "» All agents"
  local items = vim.list_extend({ toggle }, list)
  util.select(items, {
    prompt = title(opts),
    format_item = function(item)
      return type(item) == "string" and item or label(item, all)
    end,
  }, function(s)
    if not s then
      return
    end
    if s == toggle then
      return M.open({ all = not all })
    end
    ---@cast s Agentic.session
    local choices = {}
    for _, a in ipairs(M.actions) do
      if a.allowed(s) then
        choices[#choices + 1] = a
      end
    end
    util.select(choices, {
      prompt = s.name,
      format_item = function(a)
        return a.desc
      end,
    }, function(a)
      if a then
        run(a, s, function() end)
      end
    end)
  end)
end

--- Opens the sessions view: the active agent's sessions, or every agent's
--- (`all`); `ask_agents` also asks each installed agent for its own list.
---@param opts Agentic.sessions.opts?
function M.open(opts)
  opts = opts or {}
  if not util.getState().agent_id then
    util.notify("Agent not ready yet", vim.log.levels.WARN)
    return
  end
  if opts.ask_agents then
    util.notify("Asking the agents for their sessions…")
  end
  M.fetch(opts, function(list)
    if not list then
      return
    end
    local ok, Snacks = pcall(require, "snacks")
    if ok and Snacks and Snacks.picker then
      open_snacks(Snacks, list, opts)
    else
      open_select(list, opts)
    end
  end)
end

return M
