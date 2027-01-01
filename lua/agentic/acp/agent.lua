--- The ACP client: starts the agent CLI, speaks ACP to it over stdio and
--- answers its requests (permissions, files, terminals, questions). Nothing here
--- waits: every call takes a callback.
---
--- Session updates reach the UI as `session_update` events, only for the
--- active session (or the one being loaded), so late chunks from a previous
--- session never land in the current transcript.
---@class Agentic.acp.agent
local M = {}

local jsonrpc = require("agentic.acp.jsonrpc")
local events = require("agentic.acp.events")
local questions = require("agentic.acp.questions")

--- Agent command lines, unless `providers.<name>.cmd` overrides them.
---@type table<string, string[]>
M.commands = {
  claude = { "claude-agent-acp" },
  codex = { "codex-acp" },
  gemini = { "gemini", "--acp" },
  copilot = { "copilot", "--acp" },
  opencode = { "opencode", "acp" },
}

---@class Agentic.acp.Session
---@field configOptions table[]? -- raw ACP config options
---@field modes table?
---@field title string?

---@class Agentic.acp.State
---@field conn Agentic.acp.Connection?
---@field provider string?
---@field root string?
---@field init table? -- the `initialize` result
---@field sessions table<string, Agentic.acp.Session>
---@field tool_calls table<string, table<string, table>> -- per session, per tool call: merged state
---@field active string? -- session whose updates reach the UI
---@field stderr string[] -- tail of the agent's stderr
---@field starting integer? -- counts starts and stops; a start still resolving secrets gives up when it changes
local S = {
  conn = nil,
  provider = nil,
  root = nil,
  init = nil,
  sessions = {},
  tool_calls = {},
  active = nil,
  stderr = {},
}
M.state = S

--- The plugin's root directory.
---@return string
local function plugin_root()
  local source = debug.getinfo(1, "S").source:sub(2)
  return vim.fn.fnamemodify(source, ":p:h:h:h:h")
end

--- The command line (and environment) that starts `provider`'s agent.
---@param provider string
---@return string[]? cmd
---@return table<string, string|Agentic.secrets.spec>? env -- secret commands not yet run
function M.command(provider)
  local cfg = (require("agentic.config").options.providers or {})[provider] or {}
  if type(cfg.cmd) == "table" and #cfg.cmd > 0 then
    return vim.deepcopy(cfg.cmd), cfg.env
  end
  if provider == "echo" then
    -- The in-repo scripted agent (tests, demos), run by this same Neovim binary.
    return { vim.v.progpath, "--clean", "-l", vim.fs.joinpath(plugin_root(), "tests", "fixtures", "echo_agent.lua") },
      cfg.env
  end
  local cmd = M.commands[provider]
  return cmd and vim.deepcopy(cmd) or nil, cfg.env
end

---@return boolean
function M.is_running()
  return S.conn ~= nil and S.conn:is_open() and S.init ~= nil
end

---@return table? agentCapabilities
function M.capabilities()
  return S.init and S.init.agentCapabilities or nil
end

--- Whether the agent advertises a capability (dotted path).
---@param path string
---@return boolean
function M.can(path)
  local caps = M.capabilities()
  if type(caps) ~= "table" then
    return false
  end
  local v = vim.tbl_get(caps, unpack(vim.split(path, ".", { plain = true })))
  return v ~= nil and v ~= false and v ~= vim.NIL
end

-- ---------------------------------------------------------------------------
-- Config options
-- ---------------------------------------------------------------------------

---@param v any
local function val(v)
  if v == vim.NIL then
    return nil
  end
  return v
end

--- Config options in the shape the UI uses: select choices flattened
--- (grouped ones keep their group's name).
---@param options table[]?
---@return table[]
function M.view(options)
  local out = {}
  for _, op in ipairs(type(options) == "table" and options or {}) do
    local flat
    if op.type == "select" then
      flat = {}
      for _, entry in ipairs(type(op.options) == "table" and op.options or {}) do
        if val(entry.value) == nil and type(entry.options) == "table" then
          for _, choice in ipairs(entry.options) do
            flat[#flat + 1] = {
              value = choice.value,
              name = choice.name,
              description = val(choice.description),
              group = val(entry.name) or val(entry.group),
            }
          end
        else
          flat[#flat + 1] = { value = entry.value, name = entry.name, description = val(entry.description) }
        end
      end
    end
    out[#out + 1] = {
      id = op.id,
      name = op.name,
      description = val(op.description),
      category = val(op.category),
      type = op.type,
      currentValue = op.currentValue,
      options = flat,
    }
  end
  return out
end

--- A session's option, by id first, then by category.
---@param session_id string
---@param id_or_category string
---@return table?
local function find_option(session_id, id_or_category)
  local options = (S.sessions[session_id] or {}).configOptions or {}
  for _, op in ipairs(options) do
    if op.id == id_or_category then
      return op
    end
  end
  for _, op in ipairs(options) do
    if val(op.category) == id_or_category then
      return op
    end
  end
end

--- Where the model last picked for each provider is kept (applied to new
--- sessions): the workspace's `.agentic/defaults.json`.
---@param root string
---@return string
function M.defaults_file(root)
  return vim.fs.joinpath(require("agentic.acp.records").dir(root), "defaults.json")
end

---@return table<string, string>
local function read_defaults()
  if not S.root then
    return {}
  end
  local ok, lines = pcall(vim.fn.readfile, M.defaults_file(S.root))
  if not ok then
    return {}
  end
  local decoded_ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
  return decoded_ok and type(data) == "table" and data or {}
end

---@param provider string
---@param model string
local function remember_model(provider, model)
  local data = read_defaults()
  if data[provider] == model then
    return
  end
  if not S.root then
    return
  end
  data[provider] = model
  require("agentic.acp.records").write(S.root, "defaults.json", vim.json.encode(data), function() end)
end

---@param session_id string
---@return table[]
function M.config_options(session_id)
  return M.view((S.sessions[session_id] or {}).configOptions)
end

--- Sets an option (`id_or_category` matches the option's id, then its
--- category). `cb(options)` gets the updated options in the UI's shape.
---@param session_id string
---@param id_or_category string
---@param value any
---@param cb fun(options: table[]?, err: Agentic.acp.Error?)
function M.set_config_option(session_id, id_or_category, value, cb)
  local op = find_option(session_id, id_or_category)
  if not op then
    return cb(nil, { message = string.format("Config option %s not found", id_or_category) })
  end
  local params = { sessionId = session_id, configId = op.id }
  if op.type == "boolean" then
    params.type = "boolean"
    params.value = value == true or value == "true"
  else
    params.value = tostring(value)
  end
  M.request("session/set_config_option", params, function(res, err)
    if err then
      return cb(nil, err)
    end
    local session = S.sessions[session_id] or {}
    S.sessions[session_id] = session
    if type(res.configOptions) == "table" then
      session.configOptions = res.configOptions
    else
      op.currentValue = params.value
    end
    local category = val(op.category)
    if (category == "model" or category == "model_config") and S.provider then
      remember_model(S.provider, tostring(value))
    end
    cb(M.view(session.configOptions))
  end)
end

-- ---------------------------------------------------------------------------
-- Connection
-- ---------------------------------------------------------------------------

--- Sends a request to the agent.
---@param method string
---@param params table?
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.request(method, params, cb)
  if not S.conn then
    return cb(nil, { message = "the agent is not running" })
  end
  S.conn:request(method, params, cb)
end

--- Merges a tool call notification into what is known about it.
---@param session_id string
---@param update table
local function track_tool_call(session_id, update)
  local id = update.toolCallId
  if not id then
    return
  end
  S.tool_calls[session_id] = S.tool_calls[session_id] or {}
  local calls = S.tool_calls[session_id]
  if update.status == "completed" or update.status == "failed" then
    calls[id] = nil
    return
  end
  local merged = calls[id] or {}
  for k, v in pairs(update) do
    if k ~= "sessionUpdate" and v ~= vim.NIL then
      merged[k] = v
    end
  end
  calls[id] = merged
end

--- A permission request's tool call, completed from the tracked state
--- (fields present on the request win).
---@param session_id string
---@param tool_call table
---@return table
function M.resolve_tool_call(session_id, tool_call)
  local known = (S.tool_calls[session_id] or {})[tool_call.toolCallId]
  if not known then
    return tool_call
  end
  local merged = vim.deepcopy(known)
  for k, v in pairs(tool_call) do
    if v ~= vim.NIL then
      merged[k] = v
    end
  end
  return merged
end

---@param session_id string
---@param update table
function M._on_update(session_id, update)
  local kind = update.sessionUpdate
  if kind == "tool_call" or kind == "tool_call_update" then
    track_tool_call(session_id, update)
  end

  local session = S.sessions[session_id]
  if session then
    if kind == "config_option_update" and type(update.configOptions) == "table" then
      session.configOptions = update.configOptions
    elseif kind == "session_info_update" and type(update.title) == "string" then
      session.title = update.title
    end
  end

  if session_id ~= S.active then
    return
  end

  local forwarded = update
  if kind == "config_option_update" then
    forwarded = vim.tbl_extend("force", {}, update, { configOptions = M.view(update.configOptions) })
  end
  events.emit("session_update", { sessionId = session_id, updateType = kind, update = forwarded })
end

---@param method string
---@param params table
---@param respond Agentic.acp.respond
---@param raw string
local function on_request(method, params, respond, raw)
  if method == "session/request_permission" then
    local tool_call = M.resolve_tool_call(params.sessionId, type(params.toolCall) == "table" and params.toolCall or {})
    require("agentic.acp.permission").request(params, tool_call, respond)
  elseif method == "fs/read_text_file" then
    require("agentic.acp.fs").read(params, S.root, respond)
  elseif method == "fs/write_text_file" then
    require("agentic.acp.fs").write(params, S.root, respond)
  elseif method:match("^terminal/") then
    require("agentic.acp.terminal").handle(method, params, respond)
  elseif method == "elicitation/create" then
    params.__raw = raw
    require("agentic.acp.elicitation").create(params, respond)
  else
    respond(nil, { code = jsonrpc.codes.method_not_found, message = "Method not found: " .. method })
  end
end

---@param method string
---@param params table
local function on_notification(method, params)
  if method == "session/update" and type(params.update) == "table" then
    M._on_update(params.sessionId, params.update)
  end
end

--- Forgets the session state of the stopped agent.
local function reset()
  S.conn, S.init, S.active = nil, nil, nil
  S.sessions, S.tool_calls = {}, {}
  questions.withdraw()
  require("agentic.acp.terminal").reset()
  require("agentic.acp.fs").forget()
end

--- Starts `provider`'s agent in `root` and initialises it; reuses a running
--- one for the same provider and root.
---@param provider string
---@param root string
---@param cb fun(result: table?, err: Agentic.acp.Error?) result: the `initialize` result
function M.start(provider, root, cb)
  -- Agents compare paths as given: no trailing slash.
  root = vim.fs.normalize(root)
  if M.is_running() and S.provider == provider and S.root == root then
    return cb(S.init)
  end
  M.stop()

  local cmd, env = M.command(provider)
  if not cmd then
    return cb(nil, { message = "Unknown provider: " .. tostring(provider) })
  end
  if vim.fn.executable(cmd[1]) ~= 1 then
    return cb(nil, { message = string.format("`%s` (the %s agent) was not found on PATH", cmd[1], provider) })
  end

  -- Secret commands in `env` run now, for this process only; a newer start
  -- wins over one still resolving them.
  S.starting = (S.starting or 0) + 1
  local token = S.starting
  require("agentic.secrets").resolve(env, function(resolved, secret_err)
    if token ~= S.starting then
      return cb(nil, { message = "the agent was replaced while starting" })
    end
    if secret_err then
      return cb(nil, { message = secret_err })
    end
    env = resolved
    local log = require("agentic.ui.log")
    log.info("Starting agent: " .. table.concat(cmd, " "))
    S.stderr = {}

    local conn
    conn = jsonrpc.spawn({
      cmd = cmd,
      cwd = root,
      env = env,
      on_request = function(method, params, respond, raw)
        if conn == S.conn then
          on_request(method, params, respond, raw)
        else
          respond(nil, { message = "stale connection" })
        end
      end,
      on_notification = function(method, params)
        if conn == S.conn then
          on_notification(method, params)
        end
      end,
      on_stderr = function(line)
        table.insert(S.stderr, line)
        if #S.stderr > 50 then
          table.remove(S.stderr, 1)
        end
        log.debug(line)
      end,
      on_exit = function(code)
        if conn ~= S.conn then
          return
        end
        local tail = table.concat(vim.list_slice(S.stderr, math.max(1, #S.stderr - 4)), "\n")
        reset()
        events.emit("agent_exit", { code = code, provider = provider, stderr = tail })
      end,
    })
    if not conn then
      return cb(nil, { message = "could not start the agent" })
    end
    S.conn, S.provider, S.root = conn, provider, root

    local version = require("agentic.version").string
    conn:request("initialize", {
      protocolVersion = 1,
      clientInfo = { name = "agentic.nvim", version = version },
      clientCapabilities = {
        fs = { readTextFile = true, writeTextFile = true },
        terminal = true,
        elicitation = { form = vim.empty_dict(), url = vim.empty_dict() },
      },
    }, function(res, err)
      if conn ~= S.conn then
        return cb(nil, { message = "the agent was replaced while starting" })
      end
      if err then
        M.stop()
        local tail = table.concat(vim.list_slice(S.stderr, math.max(1, #S.stderr - 4)), "\n")
        return cb(nil, { message = err.message .. (tail ~= "" and ("\n" .. tail) or "") })
      end
      S.init = res
      cb(res)
    end)
  end)
end

--- Stops the agent (no `agent_exit` event).
function M.stop()
  S.starting = (S.starting or 0) + 1
  local conn = S.conn
  reset()
  if conn then
    conn:close()
  end
end

-- ---------------------------------------------------------------------------
-- Authentication
-- ---------------------------------------------------------------------------

---@param err Agentic.acp.Error?
---@return boolean
local function is_auth_error(err)
  if not err then
    return false
  end
  return err.code == jsonrpc.codes.auth_required or tostring(err.message or ""):lower():find("auth") ~= nil
end

--- Runs the `authenticate` handshake, asking which method when there are several.
---@param cb fun(ok: boolean, err: Agentic.acp.Error?)
function M.authenticate(cb)
  local methods = S.init and S.init.authMethods
  if type(methods) ~= "table" or #methods == 0 then
    return cb(false, { message = "The agent needs a sign-in, but offers no sign-in methods" })
  end
  local function run(method)
    M.request("authenticate", { methodId = method.id }, function(_, err)
      if err then
        return cb(false, { message = "Sign-in failed: " .. tostring(err.message) })
      end
      cb(true)
    end)
  end
  if #methods == 1 then
    return run(methods[1])
  end
  local options = vim.tbl_map(function(m)
    return { id = m.id, label = m.name or m.id, description = val(m.description) }
  end, methods)
  questions.ask(
    { questionId = "select_auth_method", question = "Choose how to sign in", options = options },
    function(answer)
      local id = questions.resolve(answer, options)
      for _, m in ipairs(methods) do
        if m.id == id then
          return run(m)
        end
      end
      cb(false, { message = "No sign-in method selected" })
    end
  )
end

--- Sends a request; on an authentication error, signs in and retries once.
---@param method string
---@param params table
---@param cb fun(result: table?, err: Agentic.acp.Error?)
local function request_authed(method, params, cb)
  M.request(method, params, function(res, err)
    if not is_auth_error(err) then
      return cb(res, err)
    end
    M.authenticate(function(ok, auth_err)
      if not ok then
        return cb(nil, auth_err)
      end
      M.request(method, params, cb)
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Sessions
-- ---------------------------------------------------------------------------

---@param id string
---@param res table
local function remember_session(id, res)
  local session = S.sessions[id] or {}
  session.configOptions = type(res.configOptions) == "table" and res.configOptions or session.configOptions
  session.modes = type(res.modes) == "table" and res.modes or session.modes
  S.sessions[id] = session
end

--- Creates a session and makes it the active one. Applies the model last
--- picked for this provider.
---@param cb fun(result: { sessionId: string }?, err: Agentic.acp.Error?)
function M.new_session(cb)
  local servers = require("agentic.mcp").servers()
  request_authed("session/new", { cwd = S.root, mcpServers = servers }, function(res, err)
    if err then
      return cb(nil, { message = "Failed to create a session: " .. tostring(err.message) })
    end
    local id = res.sessionId
    remember_session(id, res)
    S.active = id

    local model = S.provider and read_defaults()[S.provider]
    local op = model and (find_option(id, "model") or find_option(id, "model_config"))
    local offered = false
    for _, choice in ipairs(op and M.view({ op })[1].options or {}) do
      offered = offered or choice.value == model
    end
    if not op or not offered or op.currentValue == model then
      return cb({ sessionId = id })
    end
    M.set_config_option(id, op.id, model, function()
      cb({ sessionId = id })
    end)
  end)
end

--- Opens an existing session (`load` replays its history; `resume` only
--- reattaches) and makes it the active one.
---@param how "load"|"resume"
---@param id string
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.open_session(how, id, cb)
  local cap = how == "load" and "loadSession" or "sessionCapabilities.resume"
  if not M.can(cap) then
    return cb(nil, { message = string.format("The agent can't %s sessions", how) })
  end
  local previous = S.active
  S.active = id
  S.sessions[id] = S.sessions[id] or {}
  local servers = require("agentic.mcp").servers()
  request_authed("session/" .. how, { sessionId = id, cwd = S.root, mcpServers = servers }, function(res, err)
    if err then
      if S.active == id then
        S.active = previous
      end
      return cb(nil, { message = string.format("The agent could not %s the session: %s", how, tostring(err.message)) })
    end
    remember_session(id, res)
    cb({ success = true, sessionId = id })
  end)
end

--- Sends a prompt. `cb` runs when the turn ends.
---@param session_id string
---@param blocks table[]
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.prompt(session_id, blocks, cb)
  M.request("session/prompt", { sessionId = session_id, prompt = blocks }, cb)
end

--- Whether the agent takes messages into a running turn (the
--- `_session/steering` extension, advertised in `initialize`'s `_meta`).
---@return boolean
function M.can_steer()
  return vim.tbl_get(S.init or {}, "_meta", "steering", "supported") == true
end

--- Sends a message into the session's running turn. The result's `outcome` is
--- `injected`, or `promptRequired` when no turn could take it: the message is
--- then still ours to send as a prompt.
---@param session_id string
---@param blocks table[]
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.steer(session_id, blocks, cb)
  M.request("_session/steering", {
    sessionId = session_id,
    prompt = blocks,
    _meta = { steering = { idleBehavior = "promptRequired" } },
  }, cb)
end

--- Cancels the session's turn; its open questions are withdrawn (a pending
--- permission is answered `cancelled`, as ACP requires).
---@param session_id string
function M.cancel(session_id)
  if S.conn then
    S.conn:notify("session/cancel", { sessionId = session_id })
  end
  questions.withdraw(session_id)
end

--- The agent's sessions for the workspace (`session/list`, every page).
---@param cb fun(sessions: table[]?, err: Agentic.acp.Error?)
function M.list_sessions(cb)
  if not M.can("sessionCapabilities.list") then
    return cb({})
  end
  local all = {}
  local function page(cursor)
    M.request("session/list", { cwd = S.root, cursor = cursor }, function(res, err)
      if err then
        return cb(nil, err)
      end
      vim.list_extend(all, type(res.sessions) == "table" and res.sessions or {})
      local next_cursor = val(res.nextCursor)
      if next_cursor and next_cursor ~= cursor then
        return page(next_cursor)
      end
      cb(all)
    end)
  end
  page(nil)
end

---@param id string
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.delete_session(id, cb)
  if not M.can("sessionCapabilities.delete") then
    return cb(nil, { message = "The agent can't delete sessions" })
  end
  M.request("session/delete", { sessionId = id }, function(res, err)
    if not err then
      S.sessions[id] = nil
    end
    cb(res, err)
  end)
end

---@param id string
---@param title string
---@param cb fun(result: table?, err: Agentic.acp.Error?)
function M.set_title(id, title, cb)
  if not M.can("sessionCapabilities.title") then
    return cb(nil, { message = "The agent can't rename sessions" })
  end
  M.request("session/set_title", { sessionId = id, title = title }, cb)
end

return M
