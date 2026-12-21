--- `session/request_permission`: asks the user which of the agent's options to
--- pick. The tool call is completed from what the session's `tool_call`
--- updates reported, since a request may carry only the `toolCallId` (Codex).
---@class Agentic.acp.permission
local M = {}

local questions = require("agentic.acp.questions")

--- A readable label for a tool call: its title, else the command in its raw
--- input, else its kind, else its id.
---@param tc table
---@return string
function M.describe(tc)
  if type(tc.title) == "string" and tc.title ~= "" then
    return tc.title
  end
  local command = type(tc.rawInput) == "table" and tc.rawInput.command
  if type(command) == "string" and command ~= "" then
    return command
  elseif type(command) == "table" and #command > 0 then
    return table.concat(command, " ")
  end
  if type(tc.kind) == "string" then
    return string.format("%s (%s)", tc.kind, tostring(tc.toolCallId))
  end
  return tostring(tc.toolCallId)
end

---@param options table[]
---@param kinds string[]
---@return string?
local function option_of(options, kinds)
  for _, kind in ipairs(kinds) do
    for _, opt in ipairs(options) do
      if opt.kind == kind then
        return opt.optionId
      end
    end
  end
end

--- Handles the request. `tool_call` is the merged tool call.
---@param params table ACP RequestPermissionRequest
---@param tool_call table
---@param respond Agentic.acp.respond
function M.request(params, tool_call, respond)
  local options = params.options or {}
  local listed, choices = {}, {}
  for i, opt in ipairs(options) do
    listed[i] = string.format("%d. %s (%s)", i, opt.name, opt.kind)
    choices[i] = { id = opt.optionId, label = opt.name, description = opt.kind }
  end

  questions.ask({
    questionId = tool_call.toolCallId and ("permission_" .. tool_call.toolCallId) or nil,
    sessionId = params.sessionId,
    summary = "permission for " .. M.describe(tool_call),
    question = string.format(
      "Permission Requested: %s\n\nOptions:\n%s\n\nEnter the number of your choice:",
      M.describe(tool_call),
      table.concat(listed, "\n")
    ),
    options = choices,
  }, function(answer)
    if answer == nil then
      respond({ outcome = { outcome = "cancelled" } })
      return
    end
    local id = questions.resolve(answer, choices)
    if id then
      respond({ outcome = { outcome = "selected", optionId = id } })
      return
    end
    -- An unrecognised answer (or a dismissed picker) rejects, never aborts the turn.
    local reject = option_of(options, { "reject_once" })
    if reject then
      respond({ outcome = { outcome = "selected", optionId = reject } })
    else
      respond({ outcome = { outcome = "cancelled" } })
    end
  end)
end

return M
