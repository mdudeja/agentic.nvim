--- The calls the UI makes, each with a `cb(result, err)` callback. They talk to
--- the agent directly over ACP (`agentic.acp.agent`) and keep plugin state in
--- sync; nothing blocks.
---@class Agentic.rpc.Api
local M = {}

local agent = require("agentic.acp.agent")
local events = require("agentic.acp.events")
local state = require("agentic.state")

---@param key string
---@param value any
local function update(key, value)
  state.get().update(key, value)
end

---@param cb fun(result: table?, err: table?)?
---@param result table?
---@param err table?
local function reply(cb, result, err)
  if cb then
    cb(result, err)
  end
end

--- A call the UI still makes but that isn't available yet.
---@param what string
---@param cb fun(result: table?, err: table?)?
local function unavailable(what, cb)
  reply(cb, nil, { message = what .. " isn't available yet" })
end

---@param res table
local function on_agent_ready(res)
  update("server_ready", true)
  update("agent_id", agent.state.provider)
  -- Replace, never merge: a new provider's capabilities stand alone.
  state.get().agent_capabilities = res.agentCapabilities
  state.changed()
end

--- The agent stopped on its own (crashed, failed to sign in, killed).
events.on("agent_exit", function(data)
  local st = state.get()
  st.update("server_ready", false)
  st.update("agent_id", nil)
  st.update("session_id", nil)
  st.update("streaming", false)
  local util = require("agentic.util")
  local msg = string.format("The %s agent exited (code %s)", tostring(data.provider), tostring(data.code))
  if data.stderr and data.stderr ~= "" then
    msg = msg .. ":\n" .. data.stderr
  end
  util.notify(msg, vim.log.levels.WARN)
  if st.main_buffer and vim.api.nvim_buf_is_valid(st.main_buffer) then
    require("agentic.ui.render").notice(st.main_buffer, msg, "warn")
  end
end)

--- Starts the provider's agent for the workspace.
---@param provider string
---@param cb? fun(result: table?, err: table?)
function M.init(provider, cb)
  update("provider", provider)
  agent.start(provider, require("agentic.config").root(), function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    on_agent_ready(res)
    reply(cb, { success = true, agentId = provider, agentCapabilities = res.agentCapabilities })
  end)
end

---@return boolean
function M.is_running()
  return agent.is_running()
end

---@param cb? fun(result: table?, err: table?)
function M.list_providers(cb)
  local active = state.get().provider
  local providers = {}
  for _, name in ipairs(require("agentic.config").provider_names()) do
    providers[#providers + 1] = {
      provider = name,
      active = name == active,
      agentId = name == active and state.get().agent_id or nil,
      connected = name == active and agent.is_running(),
    }
  end
  reply(cb, { success = true, providers = providers })
end

--- Stops the current agent and starts `provider`'s.
---@param provider string
---@param cb? fun(result: table?, err: table?)
function M.switch_provider(provider, cb)
  local previous = state.get().provider
  update("provider", provider)
  agent.start(provider, require("agentic.config").root(), function(res, err)
    if err then
      update("provider", previous)
      return reply(cb, nil, err)
    end
    on_agent_ready(res)
    -- Sessions belong to the provider; the active one is gone.
    update("session_id", nil)
    update("session_name", nil)
    update("quota", nil)
    reply(cb, { success = true, agentId = provider, agentCapabilities = res.agentCapabilities })
  end)
end

---@param name? string
---@param cb? fun(result: table?, err: table?)
function M.new_session(name, cb)
  agent.new_session(function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    update("session_id", res.sessionId)
    update("session_name", name)
    update("quota", nil) -- usage is per session
    if name and name ~= "" and agent.can("sessionCapabilities.title") then
      agent.set_title(res.sessionId, name, function() end)
    end
    reply(cb, { success = true, sessionId = res.sessionId })
  end)
end

---@param how "load"|"resume"
---@param session_id string
---@param cb? fun(result: table?, err: table?)
local function open_session(how, session_id, cb)
  agent.open_session(how, session_id, function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    update("session_id", session_id)
    update("quota", nil) -- usage is per session
    reply(cb, res)
  end)
end

---@param session_id string
---@param cb? fun(result: table?, err: table?)
function M.load_session(session_id, cb)
  open_session("load", session_id, cb)
end

---@param session_id string
---@param cb? fun(result: table?, err: table?)
function M.resume_session(session_id, cb)
  open_session("resume", session_id, cb)
end

---@param session_id string
---@param new_name string
---@param cb? fun(result: table?, err: table?)
function M.rename_session(session_id, new_name, cb)
  agent.set_title(session_id, new_name, function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    if state.get().session_id == session_id then
      update("session_name", new_name)
    end
    reply(cb, vim.tbl_extend("force", { success = true }, res or {}))
  end)
end

---@param session_id string
---@param cb? fun(result: table?, err: table?)
function M.delete_session(session_id, cb)
  agent.delete_session(session_id, function(_, err)
    if err then
      return reply(cb, nil, err)
    end
    if state.get().session_id == session_id then
      update("session_id", nil)
    end
    reply(cb, { success = true })
  end)
end

--- Sends a prompt (with its contexts) to the active session; `cb` runs when
--- the turn ends.
---@param prompt string
---@param contexts table[]?
---@param cb? fun(result: table?, err: table?)
function M.ask(prompt, contexts, cb)
  local session_id = state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  update("streaming", true)
  require("agentic.acp.content").prompt(prompt, contexts or {}, function(blocks)
    agent.prompt(session_id, blocks, function(res, err)
      update("streaming", false)
      if err then
        return reply(cb, nil, err)
      end
      reply(cb, { success = true, stopReason = res.stopReason })
    end)
  end)
end

---@param question_id string
---@param answer string
---@param cb? fun(result: table?, err: table?)
function M.answer(question_id, answer, cb)
  if require("agentic.acp.questions").answer(question_id, answer) then
    reply(cb, { success = true })
  else
    reply(cb, nil, { message = "No pending question " .. tostring(question_id) })
  end
end

---@param source string? unused: sessions come from the agent
---@param cb? fun(result: table?, err: table?)
function M.list_sessions(source, cb) ---@diagnostic disable-line: unused-local
  agent.list_sessions(function(sessions, err)
    if err then
      return reply(cb, nil, err)
    end
    update("sessions", sessions)
    reply(cb, { success = true, sessions = sessions })
  end)
end

---@param session_id? string
---@param cb? fun(result: table?, err: table?)
function M.list_config_options(session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  local options = agent.config_options(session_id)
  update("config_options", options)
  reply(cb, { success = true, sessionId = session_id, configOptions = options })
end

---@param option_id string
---@param value string|boolean
---@param session_id? string
---@param cb? fun(result: table?, err: table?)
function M.set_config_option(option_id, value, session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  agent.set_config_option(session_id, option_id, value, function(options, err)
    if err then
      return reply(cb, nil, err)
    end
    update("config_options", options)
    reply(cb, { success = true, configOptions = options })
  end)
end

---@param days number?
---@param cb? fun(result: table?, err: table?)
function M.stats(days, cb) ---@diagnostic disable-line: unused-local
  unavailable("Stats", cb)
end

--- Turn checkpoints, newest first. `result.enabled` is false until
--- checkpoints are ported.
---@param session_id string?
---@param limit integer?
---@param cb? fun(result: table?, err: table?)
function M.list_checkpoints(session_id, limit, cb) ---@diagnostic disable-line: unused-local
  reply(cb, { success = true, enabled = false, checkpoints = {} })
end

---@param sha string
---@param cb? fun(result: table?, err: table?)
function M.checkpoint_changes(sha, cb) ---@diagnostic disable-line: unused-local
  unavailable("Checkpoints", cb)
end

---@param sha string
---@param path string relative to the repository root
---@param cb? fun(result: table?, err: table?)
function M.checkpoint_file(sha, path, cb) ---@diagnostic disable-line: unused-local
  unavailable("Checkpoints", cb)
end

---@param sha string
---@param paths string[]?
---@param cb? fun(result: table?, err: table?)
function M.restore_checkpoint(sha, paths, cb) ---@diagnostic disable-line: unused-local
  unavailable("Checkpoints", cb)
end

--- Cancels the session's running turn; the pending `ask` then completes.
---@param session_id? string defaults to the active session
---@param cb? fun(result: table?, err: table?)
function M.cancel_turn(session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  agent.cancel(session_id)
  reply(cb, { success = true })
end

--- Stops the agent.
---@param cb? fun(result: table?, err: table?)
function M.dispose(cb)
  agent.stop()
  local st = state.get()
  st.update("server_ready", false)
  st.update("agent_id", nil)
  st.update("session_id", nil)
  st.update("streaming", false)
  reply(cb, { success = true })
end

--- The UI's answer to a `terminal` event.
---@param request_id string
---@param response table? `{ request, params }`
---@param err table?
function M.terminal_response(request_id, response, err)
  require("agentic.acp.terminal").respond(request_id, response, err)
end

return M
