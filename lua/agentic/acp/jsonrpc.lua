--- JSON-RPC 2.0 over an agent's stdio (newline-delimited JSON), as ACP uses it.
---
--- Never blocks: the agent runs as a job, and every reply arrives through a
--- callback. Messages are handled in the order they arrive, so the response
--- to `session/prompt` can't overtake the `session/update`s sent before it.
---@class Agentic.acp.jsonrpc
local M = {}

--- Wraps `on_line` as a job `on_stdout` callback. Neovim splits output on
--- newlines but chunks it arbitrarily: the last item of each callback is a
--- partial line continued by the first item of the next one (`{""}` at EOF).
--- Large messages (e.g. a replayed session history) span several chunks.
---@param on_line fun(line: string)
---@return fun(job: integer, data: string[]?)
function M.line_splitter(on_line)
  local partial = ""
  return function(_, data)
    if not data then
      return
    end
    if #data == 1 and data[1] == "" then
      -- EOF: flush a final line that had no trailing newline.
      if partial ~= "" then
        on_line(partial)
      end
      partial = ""
      return
    end
    data[1] = partial .. data[1]
    partial = table.remove(data)
    for _, line in ipairs(data) do
      if line ~= "" then
        on_line(line)
      end
    end
  end
end

--- JSON-RPC error codes used here.
M.codes = {
  method_not_found = -32601,
  internal = -32603,
  auth_required = -32000,
}

---@class Agentic.acp.Error
---@field code integer?
---@field message string
---@field data any?

---@alias Agentic.acp.respond fun(result: table?, err: Agentic.acp.Error?)

---@class Agentic.acp.ConnectionOpts
---@field cmd string[]
---@field cwd string
---@field env table<string, string>?
---@field on_request fun(method: string, params: table, respond: Agentic.acp.respond, raw: string)
---@field on_notification fun(method: string, params: table)
---@field on_exit fun(code: integer)
---@field on_stderr fun(line: string)?

---@class Agentic.acp.Connection
---@field job integer?
---@field opts Agentic.acp.ConnectionOpts
---@field pending table<integer, fun(result: table?, err: Agentic.acp.Error?)>
---@field next_id integer
local Connection = {}
Connection.__index = Connection

--- An empty JSON object (a plain `{}` would encode as an array).
---@param t table?
---@return table
local function object(t)
  if t == nil or (type(t) == "table" and next(t) == nil) then
    return vim.empty_dict()
  end
  return t
end
M.object = object

--- Starts the agent. Returns nil and a message when it can't be started.
---@param opts Agentic.acp.ConnectionOpts
---@return Agentic.acp.Connection?
---@return string? err
function M.spawn(opts)
  local self = setmetatable({ job = nil, opts = opts, pending = {}, next_id = 0 }, Connection)
  local ok, job = pcall(vim.fn.jobstart, opts.cmd, {
    cwd = opts.cwd,
    env = opts.env,
    stdout_buffered = false,
    on_stdout = M.line_splitter(function(line)
      self:_receive(line)
    end),
    on_stderr = M.line_splitter(function(line)
      if opts.on_stderr then
        opts.on_stderr(line)
      end
    end),
    on_exit = function(_, code)
      self:_exited(code)
    end,
  })
  if not ok or type(job) ~= "number" or job <= 0 then
    local why = not ok and tostring(job) or (job == -1 and "not executable" or "invalid arguments")
    return nil, string.format("could not start `%s`: %s", table.concat(opts.cmd, " "), why)
  end
  self.job = job
  return self
end

---@return boolean
function Connection:is_open()
  return self.job ~= nil
end

---@param msg table
function Connection:_send(msg)
  if not self.job then
    return
  end
  msg.jsonrpc = "2.0"
  vim.fn.chansend(self.job, vim.json.encode(msg) .. "\n")
end

--- Sends a request; `cb(result, err)` runs when the agent replies (or exits).
---@param method string
---@param params table?
---@param cb fun(result: table?, err: Agentic.acp.Error?)?
function Connection:request(method, params, cb)
  if not self.job then
    if cb then
      cb(nil, { message = "the agent is not running" })
    end
    return
  end
  self.next_id = self.next_id + 1
  local id = self.next_id
  self.pending[id] = cb or function() end
  self:_send({ id = id, method = method, params = object(params) })
end

---@param method string
---@param params table?
function Connection:notify(method, params)
  self:_send({ method = method, params = object(params) })
end

---@param line string
function Connection:_receive(line)
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then
    -- Agents sometimes print banners or logs on stdout.
    if self.opts.on_stderr then
      self.opts.on_stderr(line)
    end
    return
  end

  local params = type(msg.params) == "table" and msg.params or {}

  if msg.method ~= nil and msg.id ~= nil then
    local id, answered = msg.id, false
    ---@type Agentic.acp.respond
    local function respond(result, err)
      if answered then
        return
      end
      answered = true
      if err then
        self:_send({ id = id, error = { code = err.code or M.codes.internal, message = err.message, data = err.data } })
      else
        self:_send({ id = id, result = object(result) })
      end
    end
    local handled, failure = pcall(self.opts.on_request, msg.method, params, respond, line)
    if not handled then
      respond(nil, { message = tostring(failure) })
    end
    return
  end

  if msg.method ~= nil then
    pcall(self.opts.on_notification, msg.method, params)
    return
  end

  local cb = msg.id ~= nil and self.pending[msg.id]
  if not cb then
    return
  end
  self.pending[msg.id] = nil
  if msg.error ~= nil and msg.error ~= vim.NIL then
    local e = type(msg.error) == "table" and msg.error or { message = tostring(msg.error) }
    -- Agents often answer "Internal error" and put the cause in `data.details`.
    local details = type(e.data) == "table" and e.data.details
    local message = type(details) == "string" and details ~= "" and details or e.message or "request failed"
    cb(nil, { code = e.code, message = message, data = e.data })
  else
    cb(msg.result ~= vim.NIL and msg.result or {}, nil)
  end
end

---@param reason string
function Connection:_fail_pending(reason)
  local pending = self.pending
  self.pending = {}
  for _, cb in pairs(pending) do
    pcall(cb, nil, { message = reason })
  end
end

---@param code integer
function Connection:_exited(code)
  if not self.job then
    return
  end
  self.job = nil
  self:_fail_pending(string.format("the agent exited (code %s)", tostring(code)))
  self.opts.on_exit(code)
end

--- Stops the agent. `on_exit` is not called for a stop asked for here.
function Connection:close()
  local job = self.job
  if not job then
    return
  end
  self.job = nil
  self:_fail_pending("the agent was stopped")
  pcall(vim.fn.jobstop, job)
end

M.Connection = Connection

return M
