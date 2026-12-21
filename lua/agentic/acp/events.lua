--- What the backend tells the UI. Handlers run in order, each protected, so a
--- failing renderer can't stop the next one or the agent connection.
---
--- Events:
---   * `session_update` `{ sessionId, updateType, update }`: ACP `session/update`
---   * `question` `{ questionId, question, options?, allowCustom? }`: answer with
---     `api.answer`
---   * `terminal` `{ request, params }`: answer with `api.terminal_response`
---   * `agent_exit` `{ code, provider, stderr }`: the agent stopped on its own
---@class Agentic.acp.events
local M = {}

---@alias Agentic.acp.event "session_update" | "question" | "terminal" | "agent_exit"

---@type table<string, fun(data: table)[]>
local handlers = {}

---@param name Agentic.acp.event
---@param handler fun(data: table)
---@return fun() unsubscribe
function M.on(name, handler)
  handlers[name] = handlers[name] or {}
  table.insert(handlers[name], handler)
  return function()
    for i, h in ipairs(handlers[name] or {}) do
      if h == handler then
        table.remove(handlers[name], i)
        return
      end
    end
  end
end

---@param name Agentic.acp.event
---@param data table
function M.emit(name, data)
  for _, handler in ipairs(vim.list_extend({}, handlers[name] or {})) do
    local ok, err = pcall(handler, data)
    if not ok then
      require("agentic.ui.log").error(string.format("%s handler failed: %s", name, tostring(err)))
    end
  end
end

--- Drops every handler (tests).
function M.clear()
  handlers = {}
end

return M
