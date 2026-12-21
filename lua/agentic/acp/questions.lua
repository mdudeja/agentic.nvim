--- Questions waiting for the user. The backend asks (a permission, a form
--- field, a choice of sign-in method), the UI shows the question and answers it
--- with `api.answer`.
---@class Agentic.acp.questions
local M = {}

---@class Agentic.acp.QuestionOption
---@field id string
---@field label string
---@field description string?

---@class Agentic.acp.Question
---@field questionId string?
---@field question string
---@field options Agentic.acp.QuestionOption[]?
---@field allowCustom boolean?
---@field sessionId string? -- ACP session it belongs to (withdrawn when its turn is cancelled)
---@field summary string? -- one line for a notification (default: the question's first line)

---@type table<string, { cb: fun(answer: string?), session: string? }>
local pending = {}
local counter = 0

--- Asks the user. `cb(answer)` gets the answer, or nil when the question was
--- withdrawn (turn cancelled, agent stopped).
---@param q Agentic.acp.Question
---@param cb fun(answer: string?)
function M.ask(q, cb)
  counter = counter + 1
  local id = q.questionId or ("question_" .. counter)
  if pending[id] then
    id = id .. "_" .. counter
  end
  pending[id] = { cb = cb, session = q.sessionId }
  require("agentic.acp.events").emit("question", {
    questionId = id,
    question = q.question,
    options = q.options,
    allowCustom = q.allowCustom,
  })
  require("agentic.notify").waiting(q.summary or tostring(q.question or ""):match("^[^\n]*") or "")
end

---@param id string
---@param answer string
---@return boolean ok
function M.answer(id, answer)
  local p = pending[id]
  if not p then
    return false
  end
  pending[id] = nil
  p.cb(answer)
  return true
end

--- Withdraws open questions (all, or only one session's).
---@param session_id string?
function M.withdraw(session_id)
  for id, p in pairs(pending) do
    if not session_id or p.session == session_id then
      pending[id] = nil
      pcall(p.cb, nil)
    end
  end
end

--- The option an answer names: its id, its label (any case) or its 1-based
--- number in the list.
---@param answer string?
---@param options Agentic.acp.QuestionOption[]
---@return string?
function M.resolve(answer, options)
  if type(answer) ~= "string" then
    return nil
  end
  local trimmed = vim.trim(answer)
  for _, opt in ipairs(options) do
    if opt.id == trimmed then
      return opt.id
    end
  end
  for _, opt in ipairs(options) do
    if opt.label:lower() == trimmed:lower() then
      return opt.id
    end
  end
  local n = tonumber(trimmed)
  if n and n >= 1 and n <= #options and n == math.floor(n) then
    return options[n].id
  end
  return nil
end

return M
