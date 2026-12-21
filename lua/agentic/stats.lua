--- Usage stats, ported from agenticv2.
---   * Token log: one JSON line per turn in the workspace's
---     `.agentic/tokens.jsonl`, from the usage the agent reports with the turn
---     (per model when it sends `_meta.quota.model_usage`).
---   * `:AgenticStats [provider] [days]`: each agent's own stats command
---     where it has a headless one, a hint where it only has a `/usage`-style
---     command, and a table of the logged tokens.
---@class Agentic.stats
local M = {}

---@class Agentic.stats.provider
---@field cmd string[]? -- headless stats command; `$DAYS` and `$SINCE` (YYYYMMDD) are substituted
---@field optional_bin boolean? -- skip quietly when `cmd[1]` isn't installed
---@field interactive string? -- slash command that shows usage inside a session

---@class Agentic.config.stats
---@field days integer? -- default period for `:AgenticStats`
---@field timeout_ms integer? -- per stats command
---@field token_log boolean? -- log each turn's token usage
---@field providers table<string, Agentic.stats.provider|false>? -- merged over the built-in ones

---@type table<string, Agentic.stats.provider>
M.providers = {
  claude = { cmd = { "ccusage", "daily", "--since", "$SINCE" }, optional_bin = true },
  gemini = { interactive = "/stats" },
  codex = { interactive = "/usage" },
  copilot = { interactive = "/usage" },
  opencode = { cmd = { "opencode", "stats", "--models", "--cost", "--days", "$DAYS" } },
}

---@return Agentic.config.stats
local function options()
  local opts = (require("agentic.config").options or {}).stats or {}
  return vim.tbl_extend("keep", opts, { days = 7, timeout_ms = 15000, token_log = true, providers = {} })
end

---@param provider string
---@return Agentic.stats.provider?
local function provider_stats(provider)
  local override = options().providers[provider]
  if override == false then
    return nil
  end
  return vim.tbl_extend("force", M.providers[provider] or {}, override or {})
end

M.file = "tokens.jsonl"

---@param v any
---@return number?
local function num(v)
  return type(v) == "number" and v or nil
end

--- The active model's name for the session, if the agent exposes one.
---@param session_id string?
---@return string?
local function model_name(session_id)
  if not session_id then
    return nil
  end
  for _, o in ipairs(require("agentic.acp.agent").config_options(session_id)) do
    if o.category == "model" or o.id == "model" then
      for _, choice in ipairs(o.options or {}) do
        if choice.value == o.currentValue then
          return choice.name or tostring(o.currentValue)
        end
      end
      return o.currentValue ~= nil and tostring(o.currentValue) or nil
    end
  end
end

--- Logs a finished turn's token usage (from the `session/prompt` result).
---@param root string
---@param provider string
---@param result table? the agent's `session/prompt` result
---@param session_id string?
function M.on_turn(root, provider, result, session_id)
  if not options().token_log or type(result) ~= "table" then
    return
  end
  local base = { ts = os.date("!%Y-%m-%dT%H:%M:%SZ"), provider = provider, session = session_id }
  local entries = {}
  local per_model = vim.tbl_get(result, "_meta", "quota", "model_usage")
  if type(per_model) == "table" and #per_model > 0 then
    for _, m in ipairs(per_model) do
      local t = type(m.token_count) == "table" and m.token_count or {}
      entries[#entries + 1] = vim.tbl_extend("force", base, {
        model = m.model,
        input = num(t.inputTokens),
        output = num(t.outputTokens),
        cached_read = num(t.cachedInputTokens),
        cached_write = num(t.cachedWriteTokens),
        total = num(t.totalTokens),
      })
    end
  elseif type(result.usage) == "table" then
    local u = result.usage
    entries[1] = vim.tbl_extend("force", base, {
      model = model_name(session_id),
      input = num(u.inputTokens),
      output = num(u.outputTokens),
      cached_read = num(u.cachedReadTokens),
      cached_write = num(u.cachedWriteTokens),
      total = num(u.totalTokens),
    })
  end
  if #entries == 0 then
    return
  end
  local lines = vim.tbl_map(vim.json.encode, entries)
  require("agentic.acp.records").append(root, M.file, table.concat(lines, "\n") .. "\n")
end

---@class Agentic.stats.row
---@field key string -- "provider · model"
---@field turns integer
---@field input integer
---@field output integer
---@field cached integer
---@field total integer

--- The workspace's logged tokens newer than `days`, summed per provider and
--- model.
---@param root string
---@param days integer
---@param cb fun(rows: Agentic.stats.row[])
function M.aggregate(root, days, cb)
  local path = vim.fs.joinpath(require("agentic.acp.records").dir(root), M.file)
  local since = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - days * 86400) --[[@as string]]
  require("agentic.acp.fs").read_file(path, function(text)
    local rows, order = {}, {}
    for line in vim.gsplit(text or "", "\n", { plain = true, trimempty = true }) do
      local ok, e = pcall(vim.json.decode, line)
      if ok and type(e) == "table" and type(e.provider) == "string" and (e.ts or "") >= since then
        local model = type(e.model) == "string" and e.model or nil
        local key = e.provider .. (model and (" · " .. model) or "")
        local r = rows[key]
        if not r then
          r = { key = key, turns = 0, input = 0, output = 0, cached = 0, total = 0 }
          rows[key] = r
          order[#order + 1] = key
        end
        local function n(v)
          return type(v) == "number" and v or 0
        end
        r.turns = r.turns + 1
        r.input = r.input + n(e.input)
        r.output = r.output + n(e.output)
        r.cached = r.cached + n(e.cached_read) + n(e.cached_write)
        r.total = r.total + n(e.total)
      end
    end
    table.sort(order)
    cb(vim.tbl_map(function(k)
      return rows[k]
    end, order))
  end)
end

---@param n integer
---@return string
local function human(n)
  if n >= 1e6 then
    return ("%.1fM"):format(n / 1e6)
  elseif n >= 1e3 then
    return ("%.1fk"):format(n / 1e3)
  end
  return tostring(n)
end

---@param s string
---@return string
local function strip_ansi(s)
  return (s:gsub("\27%[[%d;?]*[%a]", ""))
end

---@param cmd string[]
---@param days integer
---@return string[]
local function substitute(cmd, days)
  local since = os.date("%Y%m%d", os.time() - days * 86400) --[[@as string]]
  return vim.tbl_map(function(arg)
    return (arg:gsub("%$DAYS", tostring(days)):gsub("%$SINCE", since))
  end, cmd)
end

--- One provider's section (runs its stats command if it has one). `cb({})`
--- when there's nothing to show.
---@param provider string
---@param root string
---@param days integer
---@param cb fun(lines: string[])
function M.provider_section(provider, root, days, cb)
  local s = provider_stats(provider)
  if not s then
    return cb({})
  end
  local lines = { "## " .. require("agentic.config").provider_info(provider).name }
  local function finish()
    if s.interactive then
      lines[#lines + 1] = ("Send `%s` in a session with this agent."):format(s.interactive)
    end
    cb(#lines > 1 and lines or {})
  end
  if not s.cmd then
    return finish()
  end
  if vim.fn.executable(s.cmd[1]) ~= 1 then
    if s.optional_bin then
      return finish()
    end
    lines[#lines + 1] = ("`%s` is not on PATH"):format(s.cmd[1])
    return finish()
  end
  local cmd = substitute(s.cmd, days)
  local ok, err = pcall(vim.system, cmd, { cwd = root, text = true, timeout = options().timeout_ms }, function(res)
    vim.schedule(function()
      local out = res.code == 0 and res.stdout or ((res.stderr or "") ~= "" and res.stderr or res.stdout)
      lines[#lines + 1] = "`" .. table.concat(cmd, " ") .. "`"
      lines[#lines + 1] = "```"
      vim.list_extend(lines, vim.split(strip_ansi(out or ""), "\n", { trimempty = true }))
      lines[#lines + 1] = "```"
      finish()
    end)
  end)
  if not ok then
    lines[#lines + 1] = ("`%s` failed: %s"):format(cmd[1], tostring(err))
    finish()
  end
end

--- The stats as markdown lines.
---@param root string
---@param provider string? only this provider's
---@param days integer
---@param cb fun(lines: string[])
function M.collect(root, provider, days, cb)
  local config = require("agentic.config")
  local ids = {}
  for _, id in ipairs(vim.fn.sort(config.provider_names())) do
    if (not provider or id == provider) and id ~= "echo" then
      ids[#ids + 1] = id
    end
  end
  local sections, waiting = {}, #ids + 1
  local function done()
    waiting = waiting - 1
    if waiting > 0 then
      return
    end
    local lines = { ("# agentic stats · last %d day%s"):format(days, days == 1 and "" or "s"), "" }
    for _, id in ipairs(ids) do
      if #sections[id] > 0 then
        vim.list_extend(lines, sections[id])
        lines[#lines + 1] = ""
      end
    end
    lines[#lines + 1] = "## Tokens logged in this workspace"
    if #sections.tokens == 0 then
      lines[#lines + 1] = "No turns logged yet."
    else
      lines[#lines + 1] = "| provider · model | turns | input | output | cached | total |"
      lines[#lines + 1] = "|---|---:|---:|---:|---:|---:|"
      for _, r in ipairs(sections.tokens) do
        lines[#lines + 1] = ("| %s | %d | %s | %s | %s | %s |"):format(
          r.key,
          r.turns,
          human(r.input),
          human(r.output),
          human(r.cached),
          human(r.total)
        )
      end
    end
    cb(lines)
  end
  for _, id in ipairs(ids) do
    M.provider_section(id, root, days, function(lines)
      sections[id] = lines
      done()
    end)
  end
  M.aggregate(root, days, function(rows)
    sections.tokens = rows
    done()
  end)
end

--- `:AgenticStats [provider] [days]`: shows the stats in a scratch window.
---@param provider string?
---@param days integer?
function M.open(provider, days)
  local util = require("agentic.util")
  local config = require("agentic.config")
  local period = days or options().days or 7
  if provider and not vim.tbl_contains(config.provider_names(), provider) then
    return util.notify("Unknown provider: " .. provider, vim.log.levels.ERROR)
  end
  util.notify("Collecting stats…")
  M.collect(config.root(), provider, period, function(lines)
    vim.cmd("botright new")
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = "markdown"
    vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, nowait = true, desc = "Close" })
  end)
end

return M
