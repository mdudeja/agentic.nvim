--- `terminal/*` requests, run by the editor's agent shells (`ui/terminal.lua`):
--- each request is passed on as a `terminal` event, and the UI's
--- `api.terminal_response` answers the agent.
---@class Agentic.acp.terminal
local M = {}

local events = require("agentic.acp.events")

---@type table<string, fun(response: table?, err: Agentic.acp.Error?)>
local pending = {}
---@type table<string, { exitStatus: table? }>
local known = {}
local counter = 0

---@param s string
---@return string
local function shell_escape(s)
  if s:match("^[%w%-_./=:@,+]+$") then
    return s
  end
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

---@param request string
---@param params table
---@param cb fun(response: table?, err: Agentic.acp.Error?)
local function ask(request, params, cb)
  counter = counter + 1
  local id = string.format("terminal_req_%d", counter)
  params.requestId = id
  pending[id] = cb
  events.emit("terminal", { request = request, params = params })
end

--- The UI's answer to a request.
---@param request_id string
---@param response table? `{ request, params }`
---@param err Agentic.acp.Error?
---@return boolean ok
function M.respond(request_id, response, err)
  local cb = pending[request_id]
  if not cb then
    return false
  end
  pending[request_id] = nil
  cb(response, err)
  return true
end

---@param v any
local function val(v)
  if v == vim.NIL then
    return nil
  end
  return v
end

---@param method string
---@param params table
---@param respond Agentic.acp.respond
function M.handle(method, params, respond)
  if method == "terminal/create" then
    local command = { tostring(params.command) }
    for _, arg in ipairs(val(params.args) or {}) do
      command[#command + 1] = shell_escape(tostring(arg))
    end
    counter = counter + 1
    local terminal_id = string.format("term_%d_%d", os.time(), counter)
    ask("create", {
      terminalId = terminal_id,
      command = table.concat(command, " "),
      cwd = val(params.cwd),
      env = val(params.env),
      outputByteLimit = val(params.outputByteLimit),
    }, function(response, err)
      if err then
        return respond(nil, err)
      end
      local id = response and response.params and val(response.params.terminalId) or terminal_id
      known[id] = {}
      respond({ terminalId = id })
    end)
    return
  end

  local id = params.terminalId
  local record = known[id]
  if not record then
    return respond(nil, { message = "Terminal not found: " .. tostring(id) })
  end

  if method == "terminal/output" then
    ask("get_output", { terminalId = id }, function(response, err)
      if err then
        return respond(nil, err)
      end
      local p = response and response.params or {}
      if val(p.exitStatus) then
        record.exitStatus = p.exitStatus
      end
      respond({
        output = (val(p.stdout) or "") .. (val(p.stderr) or ""),
        exitStatus = record.exitStatus,
        truncated = val(p.truncated) == true,
      })
    end)
  elseif method == "terminal/wait_for_exit" then
    if record.exitStatus then
      return respond({ exitCode = val(record.exitStatus.exitCode), signal = val(record.exitStatus.signal) })
    end
    ask("wait_exit", { terminalId = id }, function(response, err)
      if err then
        return respond(nil, err)
      end
      local status = response and response.params and val(response.params.exitStatus) or {}
      record.exitStatus = status
      respond({ exitCode = val(status.exitCode), signal = val(status.signal) })
    end)
  elseif method == "terminal/kill" then
    ask("kill", { terminalId = id, signal = "SIGTERM" }, function(response, err)
      if err then
        return respond(nil, err)
      end
      if not (response and response.params and response.params.success) then
        return respond(nil, { message = "Failed to kill terminal: " .. id })
      end
      respond({})
    end)
  elseif method == "terminal/release" then
    ask("release", { terminalId = id }, function(_, err)
      known[id] = nil
      if err then
        return respond(nil, err)
      end
      respond({})
    end)
  else
    respond(nil, { code = -32601, message = "Method not found: " .. method })
  end
end

--- Fails every request the UI hasn't answered (agent stopped).
function M.reset()
  local list = pending
  pending, known = {}, {}
  for _, cb in pairs(list) do
    pcall(cb, nil, { message = "the agent stopped" })
  end
end

return M
