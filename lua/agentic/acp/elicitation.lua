--- `elicitation/create`: the agent asks the user for structured input.
---
--- A form is asked one field at a time, with the field's choices as options
--- and a typed answer allowed (except for yes/no fields). Typed answers go where
--- each agent reads them:
---   * Claude / OpenCode: `<field>_custom` holds the text
---   * Codex: `<field>_note` holds the text, the field gets "None of the above"
---   * no companion field: the text is the field's value
---@class Agentic.acp.elicitation
local M = {}

local async = require("agentic.acp.async")
local questions = require("agentic.acp.questions")

local SKIP_ID = "__skip"
local CANCEL_ID = "__cancel"
local COMPANION_SUFFIXES = { "_note", "_custom" }
local MAX_HEADER = 40

---@param s any
---@return boolean
local function is_text(s)
  return type(s) == "string" and vim.trim(s) ~= ""
end

---@param label string
---@return boolean
local function is_other(label)
  local l = label:lower()
  return l == "none of the above" or l == "other"
end

--- The selectable values of a field: enum / oneOf / multi-select / boolean.
---@param p table JSON schema of the field
---@return Agentic.acp.QuestionOption[]
function M.choices(p)
  local function titled(list)
    return vim.tbl_map(function(c)
      return {
        id = tostring(c.const),
        label = tostring(c.title or c.const),
        description = is_text(c.description) and c.description or nil,
      }
    end, type(list) == "table" and list or {})
  end
  local function plain(list)
    return vim.tbl_map(function(v)
      return { id = tostring(v), label = tostring(v) }
    end, type(list) == "table" and list or {})
  end
  if p.type == "boolean" then
    return { { id = "true", label = "Yes" }, { id = "false", label = "No" } }
  elseif p.type == "string" then
    return type(p.oneOf) == "table" and titled(p.oneOf) or plain(p.enum)
  elseif p.type == "array" then
    local items = type(p.items) == "table" and p.items or {}
    return type(items.anyOf) == "table" and titled(items.anyOf) or plain(items.enum)
  end
  return {}
end

--- Pairs each choice field with its free-text companion field, if any.
---@param properties table<string, table>
---@return table<string, string>
function M.companions(properties)
  local pairs_ = {}
  for name, p in pairs(properties) do
    if #M.choices(p) > 0 then
      for _, suffix in ipairs(COMPANION_SUFFIXES) do
        local key = name .. suffix
        if type(properties[key]) == "table" and properties[key].type == "string" then
          pairs_[name] = key
          break
        end
      end
    end
  end
  return pairs_
end

--- The question for one field. Frontends may show only the first line, so it
--- carries the question: `(1/2) [Header] Question?`. Agents differ in where
--- they put it (Codex: `title`; Claude: `description`, or the form message for
--- a single question).
---@param name string
---@param p table
---@param ctx { message: string, index: integer, total: integer, required: boolean }
---@return string
function M.prompt(name, p, ctx)
  local texts = vim.tbl_filter(is_text, { p.title, p.description })
  local function is_question(t)
    return vim.trim(t):sub(-1) == "?"
  end
  local question
  for _, t in ipairs(texts) do
    if is_question(t) then
      question = t
      break
    end
  end
  local from_message = not question and ctx.total == 1 and is_text(ctx.message) and is_question(ctx.message)
  if from_message then
    question = ctx.message
  end
  question = question or texts[1] or name

  local others = vim.tbl_filter(function(t)
    return t ~= question
  end, texts)
  local header
  for _, t in ipairs(others) do
    if #t <= MAX_HEADER and not t:find("\n") then
      header = t
      break
    end
  end

  local first = vim.tbl_filter(function(s)
    return s ~= ""
  end, {
    ctx.total > 1 and string.format("(%d/%d)", ctx.index, ctx.total) or "",
    header and ("[" .. header .. "]") or "",
    (vim.trim(question):gsub("%s*\n%s*", " ")),
    ctx.required and "" or "(optional)",
  })

  local parts = { table.concat(first, " ") }
  for _, t in ipairs(others) do
    if t ~= header then
      parts[#parts + 1] = t
    end
  end
  if not from_message and is_text(ctx.message) then
    parts[#parts + 1] = ctx.message
  end
  if p.default ~= nil and p.default ~= vim.NIL then
    parts[#parts + 1] = "Default: " .. tostring(p.default)
  end
  if p.type == "array" then
    parts[#parts + 1] = "Pick one or more (comma-separated), or type your own."
  end
  return table.concat(parts, "\n\n")
end

--- Converts a typed value to the JSON type the field declares.
---@param value string
---@param p table?
---@return any
function M.coerce(value, p)
  local t = p and p.type
  if t == "number" then
    return tonumber(value) or value
  elseif t == "integer" then
    local n = tonumber(value)
    return (n and n == math.floor(n)) and n or value
  elseif t == "boolean" then
    local l = value:lower()
    if l == "true" or l == "yes" or l == "y" or l == "1" then
      return true
    elseif l == "false" or l == "no" or l == "n" or l == "0" then
      return false
    end
    return value
  elseif t == "array" then
    return vim.tbl_filter(function(s)
      return s ~= ""
    end, vim.tbl_map(vim.trim, vim.split(value, ",", { plain = true })))
  end
  return value
end

--- Asks each field in turn. `done(content)` gets the form content, or nil
--- when the user cancelled.
---@param params table
---@param done fun(content: table?)
function M.ask_form(params, done)
  local schema = type(params.requestedSchema) == "table" and params.requestedSchema or {}
  local properties = type(schema.properties) == "table" and schema.properties or {}
  local required = {}
  for _, name in ipairs(type(schema.required) == "table" and schema.required or {}) do
    required[name] = true
  end
  local companions = M.companions(properties)
  local is_companion = {}
  for _, c in pairs(companions) do
    is_companion[c] = true
  end
  -- A decoded JSON object has no order: recover the agent's from the raw
  -- message, else use the `required` list, then the rest alphabetically.
  local names = {}
  for name in pairs(properties) do
    if not is_companion[name] then
      names[#names + 1] = name
    end
  end
  local position = {}
  local raw = type(params.__raw) == "string" and params.__raw or ""
  local from = raw:find('"properties"%s*:')
  if from then
    for _, name in ipairs(names) do
      position[name] = raw:find(vim.json.encode(name) .. "%s*:", from)
    end
  else
    for i, name in ipairs(type(schema.required) == "table" and schema.required or {}) do
      position[name] = i
    end
  end
  table.sort(names, function(a, b)
    local pa, pb = position[a] or math.huge, position[b] or math.huge
    if pa ~= pb then
      return pa < pb
    end
    return a < b
  end)

  local base = "elicitation_" .. tostring(vim.uv.hrtime())
  local message = type(params.message) == "string" and params.message or ""

  async.run(function()
    local content = {}
    for index, name in ipairs(names) do
      local p = properties[name]
      local is_required = required[name] == true
      local choices = M.choices(p)
      local options = vim.list_extend({}, choices)
      if not is_required then
        options[#options + 1] = { id = SKIP_ID, label = "Skip" }
      end
      options[#options + 1] = { id = CANCEL_ID, label = "Cancel", description = "Decline the request" }

      local answer = async.await(function(cb)
        questions.ask({
          questionId = base .. "_" .. name,
          sessionId = params.sessionId,
          question = M.prompt(name, p, { message = message, index = index, total = #names, required = is_required }),
          options = options,
          allowCustom = p.type ~= "boolean",
        }, cb)
      end)
      if answer == nil then
        return done(nil)
      end
      answer = vim.trim(answer)
      local picked = questions.resolve(answer, options)
      if picked == CANCEL_ID or answer:lower() == "cancel" then
        return done(nil)
      end

      local companion = companions[name]
      if picked == SKIP_ID or (answer == "" and not is_required) then
        -- skipped
      elseif p.type == "array" then
        local items = vim.tbl_filter(function(s)
          return s ~= ""
        end, vim.tbl_map(vim.trim, vim.split(answer, ",", { plain = true })))
        local picks, typed = {}, {}
        for _, item in ipairs(items) do
          local id = questions.resolve(item, choices)
          if id then
            picks[#picks + 1] = id
          else
            typed[#typed + 1] = item
          end
        end
        if companion and #typed > 0 then
          content[companion] = table.concat(typed, ", ")
          if #picks > 0 then
            content[name] = picks
          end
        else
          content[name] = vim.tbl_map(function(item)
            return questions.resolve(item, choices) or item
          end, items)
        end
      elseif picked or #choices == 0 then
        content[name] = M.coerce(picked or answer, p)
      elseif not companion then
        content[name] = M.coerce(answer, p)
      else
        -- Codex expects its "None of the above" choice with the text in the
        -- note; Claude and OpenCode read the text alone as the answer.
        content[companion] = answer
        local other
        for _, c in ipairs(choices) do
          if is_other(c.label) then
            other = c
            break
          end
        end
        if other then
          content[name] = other.id
        elseif is_required then
          content[name] = answer
        end
      end
    end
    done(content)
  end, function(err)
    require("agentic.ui.log").error("elicitation failed: " .. err)
    done(nil)
  end)
end

---@param params table ACP CreateElicitationRequest
---@param respond Agentic.acp.respond
function M.create(params, respond)
  if params.mode == "url" or (params.url and params.mode == nil) then
    questions.ask({
      questionId = "elicitation_url_" .. tostring(vim.uv.hrtime()),
      sessionId = params.sessionId,
      question = string.format(
        "%s\n\nOpen this URL, then confirm once you've finished:\n%s",
        tostring(params.message or ""),
        tostring(params.url)
      ),
      options = { { id = "yes", label = "Done" }, { id = "no", label = "Decline" } },
    }, function(answer)
      local accepted = questions.resolve(answer, { { id = "yes", label = "Done" } }) == "yes"
        or (type(answer) == "string" and answer:lower() == "yes")
      respond({ action = accepted and "accept" or "decline" })
    end)
    return
  end

  if type(params.requestedSchema) == "table" then
    M.ask_form(params, function(content)
      if content then
        respond({ action = "accept", content = require("agentic.acp.jsonrpc").object(content) })
      else
        respond({ action = "decline" })
      end
    end)
    return
  end

  respond({ action = "decline" })
end

return M
